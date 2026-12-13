import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Properties that must hold for any sequence of edits, faults and deliveries. Each test
/// replays from a seed, so a failure names the seed that reproduces it.
@Suite("SyncEngine: properties")
struct SyncPropertyTests {
    // MARK: Crash between any two steps

    enum CrashPoint: String, CaseIterable, CustomTestStringConvertible, Sendable {
        /// After the plan was stored, before the request left.
        case beforeSend
        /// The request never arrived (offline).
        case offline
        /// The server applied it; the answer was lost.
        case lostResponse
        /// The server applied it; the device died before reading the answer.
        case afterServer
        /// Inside the transaction that applies the answer, at each step.
        case afterAcks
        case afterRows
        case afterPurges
        case afterCursor

        var testDescription: String { rawValue }

        var writeStep: WriteStep? {
            switch self {
            case .afterAcks: .serverAcksApplied
            case .afterRows: .serverRowsWritten
            case .afterPurges: .serverPurgesApplied
            case .afterCursor: .serverCursorAdvanced
            default: nil
            }
        }

        var fault: FakeSyncServer.Fault? {
            switch self {
            case .beforeSend: .crashBeforeServer
            case .offline: .offline
            case .lostResponse: .lostResponse
            case .afterServer: .crashAfterServer
            default: nil
            }
        }
    }

    @Test(
        "A crash between any two steps converges after a restart, with every op applied once",
        arguments: CrashPoint.allCases)
    func crashBetweenSteps(point: CrashPoint) async throws {
        let server = FakeSyncServer()
        server.write("task", "remote", "title", .string("Remote"), ts: 3)
        server.write("task", "doomed", "title", .string("Doomed"), ts: 3)
        server.purge("task", "doomed")
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("local", title: "Local")
        try await device.edit("local", .priority, JSONCoding.encode(2))
        let queued = try await device.store.pendingOps(.all, limit: nil)

        if let fault = point.fault { server.update { $0.faults = [fault] } }
        device.crash(at: point.writeStep)
        let first = await device.engine(server).sync()
        #expect(first.outcome != .completed)
        device.crash(at: nil)

        // Restart: a new engine on what the store kept.
        let second = await device.engine(server).sync()

        #expect(second.outcome == .completed)
        #expect(server.applied == queued.count)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await device.registerValues() == serverRegisterValues(server))
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        #expect(try await device.store.task("remote")?.title == "Remote")
        #expect(try await device.store.task("doomed") == nil)
        #expect(try await device.store.task("local")?.priority == 2)
        #expect(try await device.store.task("local")?.syncState == .synced)
    }

    // MARK: Duplicate delivery

    @Test("Applying the same answer twice leaves the same state as applying it once", arguments: 0..<20)
    func duplicateDelivery(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        let server = FakeSyncServer()
        server.update { $0.pageSize = Int.random(in: 1...4, using: &random) }
        for step in 0..<Int.random(in: 3...12, using: &random) {
            randomRemoteWrite(server, step: step, random: &random)
        }
        let recorder = RecordingTransport(server)
        let reference = Device("opentodo-apple:device-a")
        await reference.engine(recorder).sync()

        let twice = Device("opentodo-apple:device-a")
        for response in recorder.responses {
            let copies = Int.random(in: 1...3, using: &random)
            for _ in 0..<copies {
                _ = try await twice.store.write { tx in
                    try ExchangeApplier.apply(response, sent: [], receivedAt: Fixtures.referenceDate, in: tx)
                }
            }
        }

        #expect(try await twice.registerValues() == reference.registerValues())
        #expect(try await twice.taskValues() == reference.taskValues())
        #expect(try await twice.store.syncCheckpoint().cursor == reference.store.syncCheckpoint().cursor)
    }

    @Test("A request delivered twice (lost answer, resend) is applied once by the server", arguments: 0..<10)
    func duplicateRequests(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        var opCount = 0
        for index in 0..<Int.random(in: 1...5, using: &random) {
            opCount += try await device.createTask("t\(index)", title: "Task \(index)")
        }
        let losses = Int.random(in: 1...3, using: &random)
        server.update { $0.faults = Array(repeating: .lostResponse, count: losses) }
        for _ in 0...losses { await device.engine(server).sync() }

        #expect(server.applied == opCount)
        #expect(server.backup().duplicates == opCount * losses)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    // MARK: Out-of-order and interleaved answers

    @Test("Answers applied in any order give the same rows, and the cursor never moves back", arguments: 0..<20)
    func outOfOrder(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        let server = FakeSyncServer()
        server.update { $0.pageSize = Int.random(in: 1...3, using: &random) }
        for step in 0..<Int.random(in: 4...15, using: &random) {
            randomRemoteWrite(server, step: step, random: &random)
        }
        let recorder = RecordingTransport(server)
        let reference = Device("opentodo-apple:device-a")
        await reference.engine(recorder).sync()

        let shuffled = Device("opentodo-apple:device-a")
        var highest: Int64 = 0
        for response in recorder.responses.shuffled(using: &random) {
            _ = try await shuffled.store.write { tx in
                try ExchangeApplier.apply(response, sent: [], receivedAt: Fixtures.referenceDate, in: tx)
            }
            let cursor = try await shuffled.store.syncCheckpoint().cursor
            #expect(cursor >= highest)
            highest = max(highest, cursor)
        }

        #expect(try await shuffled.registerValues() == reference.registerValues())
        #expect(try await shuffled.taskValues() == reference.taskValues())
        #expect(highest == server.latestSeq)
    }

    @Test("Two engines on one store (app and extension) interleave and still converge", arguments: 0..<10)
    func interleavedEngines(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        let server = FakeSyncServer()
        server.update { $0.pageSize = 2 }
        let device = Device("opentodo-apple:device-a")
        let app = device.engine(server)
        let extensionEngine = device.engine(server)
        var opCount = 0
        for round in 0..<6 {
            opCount += try await device.createTask("t\(round)", title: "Task \(round)")
            randomRemoteWrite(server, step: round, random: &random)
            async let first = app.sync()
            async let second = extensionEngine.sync()
            _ = await (first, second)
        }
        await app.sync()

        #expect(server.applied == opCount)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await device.registerValues() == serverRegisterValues(server))
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
    }

    // MARK: Two devices

    @Test("Two devices with random edits, faults and crashes converge to the server's state", arguments: 0..<40)
    func twoDeviceConvergence(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        let server = FakeSyncServer()
        server.update { $0.pageSize = Int.random(in: 1...50, using: &random) }
        let a = Device("opentodo-apple:device-a")
        let b = Device(
            "opentodo-apple:device-b",
            clock: TestClock(Fixtures.referenceDate.addingTimeInterval(Double.random(in: -5...5, using: &random))))
        let devices = [a, b]
        var opCount = 0
        var taskIDs: [String] = []
        for (index, device) in devices.enumerated() {
            let id = "seed-\(index)"
            opCount += try await device.createTask(id, title: "Start \(index)")
            taskIDs.append(id)
        }

        for step in 0..<60 {
            let device = devices[Int.random(in: 0...1, using: &random)]
            device.clock.advance(by: Double.random(in: 0...3, using: &random))
            switch Int.random(in: 0..<10, using: &random) {
            case 0:
                let id = "task-\(step)"
                opCount += try await device.createTask(id, title: "Created \(step)")
                taskIDs.append(id)
            case 1...5:
                // Edit only tasks this device has a row for, as the UI would.
                let known = try await device.tasks().map(\.id.rawValue)
                guard let id = known.randomElement(using: &random) else { continue }
                let (field, value) = randomFieldValue(step: step, random: &random)
                try await device.edit(id, field, value)
                opCount += 1
            default:
                await syncWithRandomFault(device, server, random: &random)
            }
        }

        // Quiet network: sync until nothing moves.
        server.update { $0.faults = [] }
        for _ in 0..<3 {
            for device in devices { await device.engine(server).sync() }
        }

        let expected = serverRegisterValues(server)
        #expect(server.applied == opCount, "every op applied exactly once")
        for device in devices {
            #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
            #expect(try await device.registerValues() == expected)
            #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        }
        #expect(try await a.taskValues() == b.taskValues())
        #expect(try await a.taskValues().count == Set(taskIDs).count)
    }

    // MARK: Batching

    @Test("1,080 queued ops go out in requests of at most 500, whole entities, in outbox order")
    func thousandOps() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        for index in 0..<90 {
            try await device.createTask("bulk-\(index)", title: "Bulk \(index)")
        }
        let queued = try await device.store.pendingOps(.all, limit: nil)
        #expect(queued.count == 1_080)

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        let requests = server.requests
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.ops.count <= 500 })
        #expect(requests.flatMap(\.ops).map(\.id) == queued.map(\.id.rawValue))
        var seen: [String: Int] = [:]
        for (index, request) in requests.enumerated() {
            for entity in Set(request.ops.map(\.entityId)) {
                #expect(seen[entity] == nil, "an entity is split across requests")
                seen[entity] = index
            }
        }
        #expect(server.applied == 1_080)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("A configured batch size above the server's maximum is capped at 1,000")
    func batchCap() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        for index in 0..<90 {
            try await device.createTask("bulk-\(index)", title: "Bulk \(index)")
        }
        var configuration = SyncEngineConfiguration.tests
        configuration = SyncEngineConfiguration(
            opsPerRequest: 5_000, automaticSync: false, jitter: configuration.jitter, timeZone: configuration.timeZone)
        await device.engine(server, configuration: configuration).sync()
        #expect(server.requests.count == 2)
        #expect(server.requests.allSatisfy { $0.ops.count <= 1_000 })
    }

    @Test("HTTP 413 splits the batch until it fits")
    func tooLarge() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.refusal(OpenTodoRefusal(statusCode: 413, code: .tooLarge))] }
        let device = Device("opentodo-apple:device-a")
        for index in 0..<4 {
            try await device.createTask("t\(index)", title: "Task \(index)")
        }
        let report = await device.engine(server).sync()
        #expect(report.outcome == .completed)
        #expect(server.requests.first?.ops.count == 24)
        #expect(server.applied == 48)
    }
}

// MARK: - Helpers

/// Passes exchanges to the server and records every answer.
final class RecordingTransport: SyncTransport {
    private let server: FakeSyncServer
    private let recorded = Mutex<[SyncResponse]>([])

    init(_ server: FakeSyncServer) {
        self.server = server
    }

    var responses: [SyncResponse] { recorded.withLock { $0 } }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        let response = try await server.exchange(request)
        recorded.withLock { $0.append(response) }
        return response
    }
}

/// Another device writes a random field of one of a few tasks or projects.
private func randomRemoteWrite(_ server: FakeSyncServer, step: Int, random: inout SeededRandom) {
    let ts = Int64.random(in: 1...40, using: &random)
    let device = ["web-device", "cli-device"].randomElement(using: &random)!
    if Int.random(in: 0..<5, using: &random) == 0 {
        server.write(
            "project", "p\(Int.random(in: 0..<2, using: &random))", "name", .string("Project \(step)"), ts: ts,
            device: device)
        return
    }
    let task = "remote-\(Int.random(in: 0..<4, using: &random))"
    switch Int.random(in: 0..<4, using: &random) {
    case 0: server.write("task", task, "title", .string("Remote \(step)"), ts: ts, device: device)
    case 1:
        server.write(
            "task", task, "priority", .number(Double(Int.random(in: 1...4, using: &random))), ts: ts, device: device)
    case 2:
        server.write(
            "task", task, "project_id", .string("p\(Int.random(in: 0..<2, using: &random))"), ts: ts, device: device)
    default: server.write("task", task, "rrule", .string("FREQ=DAILY;INTERVAL=\(step + 1)"), ts: ts, device: device)
    }
}

/// A random modelled field and a valid wire value for it.
private func randomFieldValue(step: Int, random: inout SeededRandom) -> (TaskField, Data) {
    let millis = JSONCoding.milliseconds(Fixtures.referenceDate) + Int64(step) * 1_000
    switch Int.random(in: 0..<8, using: &random) {
    case 0: return (.title, JSONCoding.encode("Edit \(step)"))
    case 1: return (.priority, JSONCoding.encode(Int.random(in: 1...4, using: &random)))
    case 2: return (.description, JSONCoding.encode(Bool.random(using: &random) ? "" : "Note \(step)"))
    case 3: return (.completedAt, JSONCoding.encode(Bool.random(using: &random) ? nil : Optional(millis)))
    case 4: return (.deletedAt, JSONCoding.encode(Bool.random(using: &random) ? nil : Optional(millis)))
    case 5:
        let due: Due? =
            Bool.random(using: &random) ? nil : .allDay(CalendarDay(year: 2026, month: 3, day: 1 + step % 28))
        return (.due, JSONCoding.encode(due))
    case 6: return (.labels, JSONCoding.encode(Bool.random(using: &random) ? [String]() : ["errands"]))
    default: return (.projectID, JSONCoding.encode(Bool.random(using: &random) ? nil : Optional("p1")))
    }
}

/// One sync of `device`, sometimes with a fault on the way or a crash in its store.
private func syncWithRandomFault(_ device: Device, _ server: FakeSyncServer, random: inout SeededRandom) async {
    let faults: [FakeSyncServer.Fault] = [.offline, .lostResponse, .crashAfterServer, .crashBeforeServer]
    let steps: [WriteStep] = [.serverAcksApplied, .serverRowsWritten, .serverPurgesApplied, .serverCursorAdvanced]
    switch Int.random(in: 0..<10, using: &random) {
    case 0...4: break
    case 5...7: server.update { $0.faults = [faults.randomElement(using: &random)!] }
    default: device.crash(at: steps.randomElement(using: &random)!)
    }
    await device.engine(server).sync()
    server.update { $0.faults = [] }
    device.crash(at: nil)
}
