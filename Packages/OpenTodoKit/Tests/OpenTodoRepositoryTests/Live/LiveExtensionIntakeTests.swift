import Foundation
import OpenTodoAPI
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// WP-51 end to end: what a widget or the Share extension queued in the App Group folder is
/// taken in by the app, stored in the account's database and sent to the server exactly
/// once, also when the app stops between storing it and removing the file.
@Suite("LiveRepository: commands from the extensions")
struct LiveExtensionIntakeTests {
    private let account = "account-1"

    private func folder() -> SharedContainer {
        SharedContainer(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("LiveExtensionIntakeTests-\(UUID().uuidString)", isDirectory: true))
    }

    /// The ops the server received for one field of one task.
    private func ops(_ server: FakeServer, _ id: TaskID, _ field: String) -> [SyncOp] {
        server.sentOps.filter { $0.entity == "task" && $0.entityId == id.rawValue && $0.field == field }
    }

    @Test("A widget completion and a shared task reach the server once", arguments: StoreKind.allCases)
    func exactlyOnce(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        let open = TaskItem(
            id: "open-task", title: "Call the plumber", due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
            createdAt: now.addingTimeInterval(-86_400))
        let h = try await Harness(kind, tasks: [open])
        h.server.seed(open)
        let container = folder()
        defer { try? FileManager.default.removeItem(at: container.url) }

        let completion = ExtensionCommand(
            accountID: account, action: .complete(open.id), issuedAt: now, source: .widget)
        let shared = ExtensionCommand(
            accountID: account, action: .create(taskID: .generate(), title: "Read later", notes: "https://example.com"),
            issuedAt: now.addingTimeInterval(1), source: .share)
        try container.enqueue(completion)
        try container.enqueue(shared)

        let report = await ExtensionCommandIntake(
            container: container, accountID: account, repository: h.repository, ledgerFile: nil, now: { now }
        ).takeIn()
        #expect(report.stored == [completion.id, shared.id])
        await h.repository.flush()
        #expect(try await h.repository.commandSyncStateSnapshot(completion.id) == .confirmed)
        #expect(try await h.repository.commandSyncStateSnapshot(shared.id) == .confirmed)
        #expect(ops(h.server, open.id, "completed_at").count == 1)
        #expect(ops(h.server, shared.taskID, "title").count == 1)

        // The app stopped before the files were removed and lost its ledger too; a new
        // launch (a new repository on the same database) takes them in again.
        try container.enqueue(completion)
        try container.enqueue(shared)
        let relaunched = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        let again = await ExtensionCommandIntake(
            container: container, accountID: account, repository: relaunched, ledgerFile: nil, now: { now }
        ).takeIn()
        #expect(again.stored.isEmpty)
        #expect(Set(again.alreadyTakenIn) == [completion.id, shared.id])
        await relaunched.flush()
        #expect(ops(h.server, open.id, "completed_at").count == 1)
        #expect(ops(h.server, shared.taskID, "title").count == 1)
        #expect(container.queuedCommands().isEmpty)
    }
}
