import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Per-command sync state from the store (issue #75): the command's ops while they are in
/// the outbox, and the outcome recorded in the transaction that removes or refuses them.
@Suite("LocalStore: command records")
struct CommandRecordStoreTests {
    let now = Fixtures.referenceDate

    /// Two ops of command `c1` on task `a`.
    func enqueue(_ store: any LocalStore, command: CommandID = "c1") async throws -> [PendingOp] {
        try await store.applyLocalChange(
            LocalChange(
                commandID: command,
                ops: [
                    LocalOp(entity: .task("a"), field: "title", value: json("\"A\"")),
                    LocalOp(entity: .task("a"), field: "priority", value: json("2")),
                ], now: now))
    }

    func state(_ store: any LocalStore, _ id: CommandID = "c1") async throws -> CommandSyncState {
        try await store.commandRecord(id).syncState
    }

    @Test("Pending, then sent, then confirmed once the server acknowledged every op", arguments: StoreKind.allCases)
    func confirmed(kind: StoreKind) async throws {
        let store = try kind.make()
        #expect(try await state(store) == .unknown)
        let ops = try await enqueue(store)
        #expect(try await state(store) == .pending)

        try await store.markOpsSent([ops[0].id])
        #expect(try await state(store) == .sent)

        // One op acknowledged, the other not sent yet: not confirmed.
        try await store.acknowledgeOps([ops[0].id])
        #expect(try await state(store) == .pending)
        #expect(try await store.commandRecord("c1").outcome == nil)

        try await store.markOpsSent([ops[1].id])
        #expect(try await state(store) == .sent)
        try await store.acknowledgeOps([ops[1].id])
        let record = try await store.commandRecord("c1")
        #expect(record.ops.isEmpty)
        #expect(record.outcome == .confirmed)
        #expect(record.syncState == .confirmed)
        // Another command is unaffected.
        #expect(try await state(store, "c2") == .unknown)
    }

    @Test(
        "A failed send needs Retry; after the retry the command is sent and then confirmed",
        arguments: StoreKind.allCases)
    func failureAndRetry(kind: StoreKind) async throws {
        let store = try kind.make()
        let ops = try await enqueue(store)
        try await store.markOpsSent(ops.map(\.id))
        try await store.markOpsFailed(ops.map(\.id), error: .expired)
        #expect(try await state(store) == .failed(.expired))

        try await store.retryFailedOps()
        #expect(try await state(store) == .sent)

        try await store.markOpsSent(ops.map(\.id))
        try await store.acknowledgeOps(ops.map(\.id))
        #expect(try await state(store) == .confirmed)
    }

    @Test("The latest failure is reported", arguments: StoreKind.allCases)
    func latestFailure(kind: StoreKind) async throws {
        let store = try kind.make()
        let ops = try await enqueue(store)
        try await store.markOpsFailed([ops[0].id], error: .offline)
        try await store.markOpsFailed([ops[1].id], error: .expired)
        #expect(try await state(store) == .failed(.expired))
    }

    @Test(
        "A refusal is final: it outlives the ops and is never replaced by a later acknowledgement",
        arguments: StoreKind.allCases)
    func rejected(kind: StoreKind) async throws {
        let store = try kind.make()
        let ops = try await enqueue(store)
        try await store.markOpsSent(ops.map(\.id))
        // The server refuses the title and stores the priority, in the order the sync
        // engine applies an answer: acknowledgements first, then refusals.
        try await store.acknowledgeOps([ops[1].id])
        try await store.markOpsRejected([OpRejection(opID: ops[0].id, reason: "forbidden")])
        #expect(try await state(store) == .rejected(reason: "forbidden"))

        // The user discards the refusal: still rejected.
        try await store.removePendingOps([ops[0].id])
        #expect(try await state(store) == .rejected(reason: "forbidden"))

        // Refusal first, the last op acknowledged afterwards: still rejected.
        let second = try await enqueue(store, command: "c2")
        try await store.markOpsSent(second.map(\.id))
        try await store.markOpsRejected([OpRejection(opID: second[0].id, reason: "invalid")])
        #expect(try await state(store, "c2") == .rejected(reason: "invalid"))
        try await store.acknowledgeOps([second[1].id])
        try await store.removePendingOps([second[0].id])
        #expect(try await store.commandRecord("c2").outcome == .rejected(reason: "invalid"))
        #expect(try await state(store, "c2") == .rejected(reason: "invalid"))
    }

    @Test("A refused op the command still holds wins over a failed one", arguments: StoreKind.allCases)
    func refusalBeatsFailure(kind: StoreKind) async throws {
        let ops = [
            PendingOp(
                id: "o1", commandID: "c1", entity: .task("a"), field: "title", value: json("1"), ts: 1, device: "d",
                status: .failed(.offline), attempts: 1, createdAt: now),
            PendingOp(
                id: "o2", commandID: "c1", entity: .task("a"), field: "due", value: json("1"), ts: 1, device: "d",
                status: .rejected(reason: "invalid"), attempts: 1, createdAt: now),
        ]
        #expect(CommandRecord(ops: ops).syncState == .rejected(reason: "invalid"))
        #expect(CommandRecord(ops: [ops[0]]).syncState == .failed(.offline))
    }

    @Test("Undone before sending: cancelled; a command without ops: confirmed at once", arguments: StoreKind.allCases)
    func cancelledAndNothingToSend(kind: StoreKind) async throws {
        let store = try kind.make()
        _ = try await enqueue(store)
        try await store.applyLocalChange(LocalChange(commandID: "undo-c1", cancelling: "c1", now: now))
        #expect(try await state(store) == .cancelled)
        #expect(try await store.commandRecord("undo-c1").outcome == .nothingToSend)
        #expect(try await state(store, "undo-c1") == .confirmed)
    }

    @Test("An outcome is written with the acknowledgement, or not at all", arguments: StoreKind.allCases)
    func atomicity(kind: StoreKind) async throws {
        let faults = FaultSwitch()
        let store = try kind.make(faults: faults)
        let ops = try await enqueue(store)
        try await store.markOpsSent(ops.map(\.id))
        faults.fail(at: .serverRowsWritten)
        await #expect(throws: SimulatedCrash.self) {
            try await store.applyServerChanges(ServerChanges(acknowledged: ops.map(\.id), cursor: 1))
        }
        #expect(try await state(store) == .sent)
        faults.fail(at: nil)
        try await store.applyServerChanges(ServerChanges(acknowledged: ops.map(\.id), cursor: 1))
        #expect(try await state(store) == .confirmed)
    }

    @Test("Outcomes survive reopening the database")
    func survivesRestart() async throws {
        let url = try TemporaryDatabase.makeURL()
        do {
            let store = try SQLiteLocalStore(fileURL: url)
            let ops = try await enqueue(store)
            try await store.markOpsSent(ops.map(\.id))
            try await store.acknowledgeOps(ops.map(\.id))
            _ = try await enqueue(store, command: "c2")
        }
        let reopened = try SQLiteLocalStore(fileURL: url)
        #expect(try await state(reopened) == .confirmed)
        #expect(try await state(reopened, "c2") == .pending)
    }

    @Test("The record is observable", arguments: StoreKind.allCases)
    func observable(kind: StoreKind) async throws {
        let store = try kind.make()
        let records = store.observeCommandRecord("c1")
        let ops = try await enqueue(store)
        try await store.markOpsSent(ops.map(\.id))
        try await store.acknowledgeOps(ops.map(\.id))
        let confirmed = await value(from: records) { $0.syncState == .confirmed }
        #expect(confirmed?.outcome == .confirmed)
    }

    @Test("The log keeps the newest outcomes and drops the oldest beyond its limit")
    func logLimit() throws {
        var log = CommandOutcomeLog()
        for index in 0...CommandOutcomeLog.limit {
            log.record(.confirmed, for: CommandID("c\(index)"))
        }
        #expect(log.entries.count == CommandOutcomeLog.limit)
        #expect(log.outcome(of: "c0") == nil)
        #expect(log.outcome(of: "c1") == .confirmed)
        #expect(log.outcome(of: CommandID("c\(CommandOutcomeLog.limit)")) == .confirmed)
        // Recording again moves an entry to the newest end.
        log.record(.cancelled, for: "c1")
        #expect(log.entries.last?.command == "c1")
        #expect(log.entries.count == CommandOutcomeLog.limit)
        // Round-trips through its stored form.
        #expect(try CommandOutcomeLog.decode(JSONEncoder().encode(log)) == log)
        #expect(throws: LocalStoreError.self) { try CommandOutcomeLog.decode(Data("x".utf8)) }
    }
}
