import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

@Suite("Outbox batches, wire ops and preferences")
struct OutboxBatchPlannerTests {
    private func op(_ entity: String, _ sequence: Int64, value: String = "1", device: String = "d") -> PendingOp {
        PendingOp(
            id: OpID("op-\(sequence)"), entity: .task(TaskID(entity)), field: "title", value: Data(value.utf8),
            ts: 1, device: device, sequence: sequence, createdAt: Fixtures.referenceDate)
    }

    @Test("Batches keep each entity's ops together and stay in outbox order")
    func entities() {
        let ops = [op("a", 1), op("b", 2), op("a", 3), op("c", 4), op("b", 5)]
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 3).map(\.sequence) == [1, 3])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 4).map(\.sequence) == [1, 2, 3, 5])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 1).map(\.sequence) == [1, 3])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 500).count == 5)
        #expect(OutboxBatchPlanner.nextBatch([], limit: 500).isEmpty)
    }

    @Test("The byte budget ends a batch at an entity boundary; one oversized entity goes alone")
    func bytes() {
        let big = String(repeating: "x", count: 3_000)
        let ops = [op("a", 1, value: "\"\(big)\""), op("b", 2, value: "\"\(big)\""), op("c", 3)]
        let one = OutboxBatchPlanner.estimatedBytes(ops[0])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 500, byteLimit: one * 2 - 1).map(\.sequence) == [1])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 500, byteLimit: one * 2).map(\.sequence) == [1, 2])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 500, byteLimit: 10).map(\.sequence) == [1])
    }

    @Test("An entity with more than 1,000 ops is sent in parts of at most 1,000")
    func hugeEntity() {
        let ops = (1...1_500).map { op("a", Int64($0)) }
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 500).count == 1_000)
    }

    @Test("Wire ops: malformed IDs, non-JSON and oversized values are not sendable")
    func wireOps() {
        #expect(OutboxBatchPlanner.wireOp(op("ok-id_1.2:3@4+5=6~7", 1), deviceID: "me") != nil)
        #expect(OutboxBatchPlanner.wireOp(op("has space", 1), deviceID: "me") == nil)
        #expect(OutboxBatchPlanner.wireOp(op(String(repeating: "a", count: 65), 1), deviceID: "me") == nil)
        #expect(OutboxBatchPlanner.wireOp(op("a", 1, value: "{not json"), deviceID: "me") == nil)
        let tooBig = "\"" + String(repeating: "x", count: 64 * 1_024) + "\""
        #expect(OutboxBatchPlanner.wireOp(op("a", 1, value: tooBig), deviceID: "me") == nil)
    }

    @Test(
        "Device IDs only the server may use are replaced by this device's ID",
        arguments: [
            ("server", false), ("server:import", false), ("agent:x", false), ("caldav:x", false), ("issues:x", false),
            ("rule:x", false), ("calsync:x", false), ("public:x", false), ("page:x", false), ("", false),
            ("web-device", true), ("opentodo-apple:abc", true), ("serverless", true),
        ])
    func devices(device: String, isClient: Bool) {
        #expect(OutboxBatchPlanner.isClientDevice(device) == isClient)
        let wire = OutboxBatchPlanner.wireOp(op("a", 1, device: device), deviceID: "me")
        #expect(wire?.device == (isClient ? device : "me"))
    }

    @Test("An op that cannot be sent is marked failed and reported; the rest of the outbox goes out")
    func unsendable() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.op(.task("bad id"), "title", JSONCoding.encode("Bad"))
        try await device.createTask("good", title: "Good")

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics == [.unsendableOp(entity: .task("bad id"), field: "title")])
        #expect(server.applied == 12)
        let left = try await device.store.pendingOps(.all, limit: nil)
        #expect(left.count == 1)
        #expect(left.first?.status == .failed(.contract()))
    }

    @Test(
        "day_start: HH:MM from 00:00 to 06:00; anything else reads as midnight",
        arguments: [
            ("04:30", 270), ("00:00", 0), ("06:00", 360), ("06:01", 0), ("4:30", 0), ("", 0), ("24:00", 0),
            ("ab:cd", 0),
        ])
    func dayStart(text: String, minutes: Int) {
        #expect(UserPreferences.dayStartMinutes(text) == minutes)
    }

    @Test("day_start is midnight when nothing was synced")
    func dayStartMissing() async throws {
        let device = Device("opentodo-apple:device-a")
        #expect(try await UserPreferences.dayStartMinutes(in: device.store) == 0)
    }

    @Test("week_start: the synced value; System when nothing was synced or the value is unknown")
    func weekStart() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        #expect(try await UserPreferences.weekStart(in: device.store) == .system)

        server.write("user_prefs", "me", "week_start", .string("sun"), ts: 1)
        await device.engine(server).sync()
        #expect(try await UserPreferences.weekStart(in: device.store) == .sunday)

        server.write("user_prefs", "me", "week_start", .string("thu"), ts: 2)
        await device.engine(server).sync()
        #expect(try await UserPreferences.weekStart(in: device.store) == .system)
    }

    @Test("The engine runs on the SQLite store too: registers, metadata, cursor and restamps persist")
    func sqlite() async throws {
        let server = FakeSyncServer()
        server.update { $0.maximumAhead = 60_000 }
        server.write("task", "remote", "title", .string("Remote"), ts: 3)
        let store = try SQLiteLocalStore.inMemory()
        let clock = TestClock(Fixtures.referenceDate.addingTimeInterval(600))
        let now = clock.now
        let task = TaskItem(id: "local", title: "Local", createdAt: now)
        _ = try await store.write { tx in
            try tx.applyLocalChange(
                LocalChange(
                    commandID: .generate(), tasks: [task],
                    ops: TaskField.allCases.filter { $0.isWritten(creating: task) }.map {
                        LocalOp(entity: .task(task.id), field: $0.rawValue, value: $0.value(of: task))
                    },
                    now: now))
        }
        let engine = SyncEngine(store: store, transport: server, clock: clock.engineClock, configuration: .tests)

        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(server.requests.count == 2, "refused with clock_skew, restamped, resent")
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await store.task("remote")?.title == "Remote")
        #expect(try await store.syncCheckpoint().cursor == server.latestSeq)
        let metadata = try await store.write { tx in try SyncMetadata.read(tx) }
        #expect(metadata.firstCopyComplete)
        await engine.sync()
        #expect(server.requests.last?.features?.contains("latest_docs") == false)
    }
}
