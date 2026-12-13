import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoPersistence

@Suite("Durable Watch receipts")
struct LiveWatchReceiptTests {
    private let key = "fixture-account"
    private let task = TaskItem(id: "fixture-task", title: "Synthetic task", createdAt: Fixtures.referenceDate)

    private func repository(_ h: Harness, store: any LocalStore) -> LiveRepository {
        LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
    }

    private func bridge(_ repository: LiveRepository, _ transport: AckRecorder, storage: InMemoryWatchBridgeStorage)
        -> PhoneWatchBridge
    {
        PhoneWatchBridge(
            transport: transport, storage: storage,
            port: .init(
                perform: { command in
                    try await repository.performFromWatch(command)
                    return command.id
                }, commandSyncState: { try await repository.commandSyncStateSnapshot($0) }),
            accountKey: key, calendar: Fixtures.referenceCalendar, timing: .immediate, now: { Fixtures.referenceDate })
    }

    private func complete(_ id: CommandID) throws -> WatchEnvelope {
        try .commands([.complete(task.id, id: id, issuedAt: Fixtures.referenceDate, accountKey: key)])
    }

    @Test("A receipt write failure rolls back the task and its outbox together")
    func receiptRollback() async throws {
        let h = try await Harness()
        let failing = Mutex(true)
        let store = try SQLiteLocalStore.inMemory(faultInjector: { step in
            if step == .watchReceiptWritten, failing.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        })
        try await store.write { [task] in try $0.upsertTask(task) }
        let repo = repository(h, store: store)
        let transport = AckRecorder()
        let phone = bridge(repo, transport, storage: InMemoryWatchBridgeStorage())
        let message = try complete("rollback")
        await phone.receive(message)
        #expect(transport.stages(of: "rollback").isEmpty)
        #expect(try await store.task(task.id)?.completedAt == nil)
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)

        failing.withLock { $0 = false }
        await phone.receive(message)
        #expect(transport.stages(of: "rollback") == [.received])
        #expect(try await store.task(task.id)?.completedAt == Fixtures.referenceDate)
    }

    @Test("The database recovers acknowledgement after a restart without the bridge ledger")
    func acknowledgedAfterRestart() async throws {
        let h = try await Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("fixture.sqlite")
        let store = try SQLiteLocalStore(fileURL: database)
        h.server.seed(task)
        let repo = repository(h, store: store)
        await repo.refresh()
        let failingLedger = InMemoryWatchBridgeStorage()
        failingLedger.setSaveFailure(CocoaError(.fileWriteOutOfSpace))
        let first = AckRecorder()
        let command = try complete("restart")
        await bridge(repo, first, storage: failingLedger).receive(command)
        #expect(first.stages(of: "restart").isEmpty)
        await repo.flush()
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        try await store.write { try $0.setSyncMetadata(nil, for: CommandOutcomeLog.key) }
        let opCount = h.server.appliedOpCount

        let reopened = try SQLiteLocalStore(fileURL: database)
        let restarted = repository(h, store: reopened)
        let second = AckRecorder()
        await bridge(restarted, second, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(second.stages(of: "restart") == [.received, .synced])
        #expect(try await reopened.pendingOps(.all, limit: nil).isEmpty)
        #expect(h.server.appliedOpCount == opCount)
    }

    @Test(
        "A Watch occurrence with a lost reply is confirmed after restart without another REST write",
        arguments: [false, true])
    func occurrenceAfterRestart(last: Bool) async throws {
        let h = try await Harness(.sqlite)
        let day = CalendarDay(year: 2026, month: 3, day: 11)
        let next = day.adding(days: 7)
        var series = task
        series.due = .allDay(day)
        h.server.seedSeries(series, next: last ? [] : [next])
        await h.repository.refresh()
        h.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let first = AckRecorder()
        let command = try complete("occurrence")
        await bridge(h.repository, first, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(first.stages(of: "occurrence").isEmpty)
        let requestCount = h.server.requests.filter { $0.hasPrefix("POST") && $0.hasSuffix("/complete") }.count
        #expect(requestCount == 1)

        h.server.update { $0.network = .up }
        let restarted = repository(h, store: h.store)
        let second = AckRecorder()
        await bridge(restarted, second, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(second.stages(of: "occurrence") == [.received, .synced])
        #expect(h.server.requests.filter { $0.hasPrefix("POST") && $0.hasSuffix("/complete") }.count == requestCount)
        let saved = try #require(try await h.task(task.id))
        #expect(saved.due?.date == (last ? day : next))
        #expect(saved.isCompleted == last)
    }
}
