import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A proxy in front of the server that answers some requests itself.
private final class BlockingTransport: SyncTransport {
    let server: FakeSyncServer
    /// The failure the transport reports for a request, or `nil` to pass it on.
    let block: @Sendable (SyncRequest) -> AppError?
    let blocked = Mutex<[SyncRequest]>([])

    init(server: FakeSyncServer, block: @escaping @Sendable (SyncRequest) -> AppError?) {
        self.server = server
        self.block = block
    }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        if let error = block(request) {
            blocked.withLock { $0.append(request) }
            throw error
        }
        return try await server.exchange(request)
    }
}

@Suite("SyncEngine: ops of a blocked request are sent again in order (issues #31, #14)")
struct BlockedRequestRecoveryTests {
    private let completed = JSONCoding.encode(Optional(Int64(1_773_223_300_000)))

    private func fields(_ request: SyncRequest, of id: String) -> [String] {
        request.ops.filter { $0.entityId == id }.map(\.field)
    }

    private func statuses(_ device: Device, of id: String) async throws -> [PendingOpStatus] {
        try await device.store.pendingOps(.entity(.task(TaskID(id))), limit: nil).map(\.status)
    }

    @Test(
        "A task created offline, blocked once, then completed after a restart arrives whole",
        arguments: [AppError.challenge(cfRay: "ray"), .contract()])
    func createdOfflineThenCompleted(blockedWith error: AppError) async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(error)] }
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Offline")

        let first = await device.engine(server).sync()
        #expect(first.outcome == .stopped(error))
        #expect(try await statuses(device, of: "t") == Array(repeating: .failed(error), count: created))

        // The app is restarted, the task is checked off, and the block is gone.
        try await device.edit("t", .completedAt, completed)
        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.values("task", "t")["title"] == .string("Offline"))
        #expect(server.values("task", "t")["completed_at"] == .number(1_773_223_300_000))
        // `completed_at` never travels without the ops that create the task, and after them.
        let carrying = server.requests.filter { !fields($0, of: "t").isEmpty }
        #expect(carrying.count == 1)
        #expect(carrying.first.map { fields($0, of: "t") }?.count == created + 1)
        #expect(carrying.first.map { fields($0, of: "t") }?.last == "completed_at")
        #expect(server.applied == created + 1)
    }

    @Test("While a task is held, its later ops wait and other tasks are sent; releases back off")
    func heldEntityWaitsOthersGo() async throws {
        let server = FakeSyncServer()
        let blocksHeld = Mutex(true)
        // A proxy that answers every request carrying the task `held` with an HTML page.
        let transport = BlockingTransport(server: server) { request in
            blocksHeld.withLock { $0 } && request.ops.contains { $0.entityId == "held" } ? .contract() : nil
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(transport)
        let created = try await device.createTask("held", title: "Held")
        #expect(await engine.sync().outcome == .stopped(.contract()))

        try await device.edit("held", .completedAt, completed)
        try await device.createTask("free", title: "Free")
        let second = await engine.sync()

        #expect(second.outcome == .completed, "The run ends although the held task's edit is still queued")
        #expect(second.exchanges == 1)
        #expect(server.ids("task") == ["free"])
        #expect(transport.blocked.withLock { $0.count } == 1, "Nothing of the held task was sent again")
        #expect(try await statuses(device, of: "held").last == .pending)

        // After the wait the held ops are tried once, whole and in order, and blocked again.
        device.clock.advance(by: 20)
        let third = await engine.sync()
        #expect(third.outcome == .stopped(.contract()))
        #expect(transport.blocked.withLock { $0.last.map { $0.ops.map(\.field).last } } == "completed_at")
        #expect(transport.blocked.withLock { $0.last?.ops.count } == created + 1)
        #expect(try await statuses(device, of: "held") == Array(repeating: .failed(.contract()), count: created + 1))

        // The next attempt waits twice as long: runs in between send nothing of the task.
        device.clock.advance(by: 39)
        for _ in 0..<3 { #expect(await engine.sync().outcome == .completed) }
        #expect(transport.blocked.withLock { $0.count } == 2)

        blocksHeld.withLock { $0 = false }
        device.clock.advance(by: 1)
        #expect(await engine.sync().outcome == .completed)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.values("task", "held")["title"] == .string("Held"))
        #expect(server.values("task", "held")["completed_at"] == .number(1_773_223_300_000))
    }

    @Test("A clock set back does not hold the changes of a blocked request back for a day")
    func clockSetBackKeepsReleaseWait() async throws {
        let server = FakeSyncServer()
        let blocks = Mutex(true)
        // A proxy that answers every request carrying ops with an HTML page, for a while.
        let transport = BlockingTransport(server: server) { request in
            blocks.withLock { $0 } && !request.ops.isEmpty ? .contract() : nil
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(transport)
        try await device.createTask("t", title: "Held")
        #expect(await engine.sync().outcome == .stopped(.contract()))

        // The block is gone, the clock is set back by a day, and the 20 s wait passes.
        blocks.withLock { $0 = false }
        device.clock.adjustWallClock(by: -86_400)
        device.clock.advance(by: 20)
        #expect(await engine.sync().outcome == .completed)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.values("task", "t")["title"] == .string("Held"))
    }

    @Test("A block that stays is probed without ops: nothing is resent and no run loops")
    func persistentBlock() async throws {
        let server = FakeSyncServer()
        let transport = BlockingTransport(server: server) { _ in .challenge(cfRay: nil) }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(transport)
        try await device.createTask("t", title: "Blocked")
        _ = await engine.sync()
        device.clock.advance(by: 3_600)

        for _ in 0..<5 { #expect(await engine.sync().outcome == .stopped(.challenge(cfRay: nil))) }

        let requests = transport.blocked.withLock { $0 }
        #expect(requests.count == 6, "One request per run")
        #expect(requests.dropFirst().allSatisfy { $0.ops.isEmpty })
    }

    @Test("Ops failed before this version with a cause that names a blocked request are adopted")
    func failedByAnEarlierVersion() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("challenge", title: "Challenge")
        try await device.createTask("signin", title: "Sign in")
        try await device.createTask("unclear", title: "Unclear")
        // As the earlier version left them: failed, nothing recorded beside the status.
        let failures: [(String, AppError)] = [
            ("challenge", .challenge(cfRay: nil)), ("signin", .unauthorized), ("unclear", .contract()),
        ]
        for (id, error) in failures {
            let ids = try await device.store.pendingOps(.entity(.task(TaskID(id))), limit: nil).map(\.id)
            try await device.store.write { try $0.markOpsFailed(ids, error: error) }
        }
        try await device.edit("challenge", .completedAt, completed)

        #expect(await device.engine(server).sync().outcome == .completed)

        #expect(server.ids("task") == ["challenge", "signin"])
        #expect(server.values("task", "challenge")["title"] == .string("Challenge"))
        #expect(server.requests.count == 2, "A request without the held ops, then one with all of them")
        #expect(server.requests.first?.ops.isEmpty == true)
        // A plain `contract()` was also recorded for refusals: it waits for Retry.
        let left = try await device.store.pendingOps(.all, limit: nil)
        #expect(!left.isEmpty && left.allSatisfy { $0.entity.id == "unclear" && $0.status == .failed(.contract()) })

        try await device.store.retryFailedOps()
        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(server.values("task", "unclear")["title"] == .string("Unclear"))
    }

    @Test("A rejected token holds the ops until an exchange succeeds, in order")
    func signIn() async throws {
        let server = FakeSyncServer()
        let refusal = OpenTodoRefusal(statusCode: 401, code: .unauthorized)
        server.update { $0.faults = [.refusal(refusal), .refusal(refusal)] }
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Sign in")
        #expect(await device.engine(server).sync().outcome == .stopped(.unauthorized))

        try await device.edit("t", .completedAt, completed)
        #expect(await device.engine(server).sync().outcome == .stopped(.unauthorized))
        #expect(server.requests.isEmpty)
        #expect(try await statuses(device, of: "t").last == .pending, "Not sent alone, not failed")

        // Signed in again.
        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(server.requests.map(\.ops.count) == [0, created + 1])
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("Ops the server refused are not sent again and do not hold their entity")
    func refusedRequestsStayFailed() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.refusal(OpenTodoRefusal(statusCode: 403, code: .forbidden))] }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        let created = try await device.createTask("t", title: "Refused")
        #expect(await engine.sync().outcome == .stopped(.contract()))

        try await device.edit("t", .completedAt, completed)
        device.clock.advance(by: 3_600)
        #expect(await engine.sync().outcome == .completed)
        #expect(await device.engine(server).sync().outcome == .completed)

        #expect(server.applied == 1, "Only the later edit, as before this change")
        let left = try await device.store.pendingOps(.all, limit: nil)
        #expect(left.count == created && left.allSatisfy { $0.status == .failed(.contract()) })
    }

    @Test("Retry sends held ops at once and clears the wait")
    func retry() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.challenge(cfRay: nil))] }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        let created = try await device.createTask("t", title: "Retry")
        _ = await engine.sync()

        try await device.store.retryFailedOps()
        await engine.resetFailures()
        #expect(await engine.sync().outcome == .completed)

        #expect(server.requests.map(\.ops.count) == [created])
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("SQLite: ops waiting behind a held op do not use up the batch's prefix")
    func sqlitePrefix() async throws {
        let store = try SQLiteLocalStore.inMemory()
        func enqueue(_ ids: [String]) async throws -> [PendingOp] {
            let value = JSONCoding.encode("Synthetic")
            let ops = ids.map { LocalOp(entity: .task(TaskID($0)), field: "title", value: value) }
            return try await store.write { try $0.enqueue(ops, commandID: nil, now: Fixtures.referenceDate) }
        }
        func prepare(limit: Int) async throws -> ExchangePlan {
            try await store.write {
                try ExchangePlan.prepare(
                    in: $0, opLimit: limit, byteLimit: 2_000_000, timeZone: Fixtures.referenceCalendar.timeZone,
                    now: Fixtures.referenceDate)
            }
        }
        let first = try await enqueue(["held"])
        try await store.write { try HeldOps.hold(first, error: .challenge(cfRay: nil), in: $0) }
        let later = try await enqueue(["held", "held", "held", "a", "b"])

        #expect(try await prepare(limit: 2).sent.map(\.id) == [later[3].id, later[4].id])
        let more = try await store.write { try ExchangePlan.hasOpsToSend(in: $0) }
        #expect(more)
        try await store.write { try $0.acknowledgeOps([later[3].id, later[4].id]) }
        #expect(try await prepare(limit: 2).sent.isEmpty)
        let none = try await store.write { try ExchangePlan.hasOpsToSend(in: $0) }
        #expect(!none)

        let released = try await store.write { try HeldOps.release(in: $0) }
        #expect(released == 1)
        #expect(try await prepare(limit: 2).sent.map(\.id) == first.map(\.id) + later[0..<3].map(\.id))
    }
}
