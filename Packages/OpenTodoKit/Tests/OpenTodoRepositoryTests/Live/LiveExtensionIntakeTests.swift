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

    @Test("Local completion edits supersede the plan before sync", arguments: StoreKind.allCases)
    func pendingReopen(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        let child = TaskItem(id: "child", title: "Check the meter", createdAt: now)
        let h = try await Harness(kind, tasks: [child])
        let plan = Command.complete(child, at: now)
        let revisions = try await h.repository.completionRevisions(of: [child.id])
        let expected = try #require(revisions[child.id])
        try await h.repository.perform(.complete(child, at: now.addingTimeInterval(1)))
        let completed = try #require(try await h.task(child.id))
        let reopen = try #require(Command.uncomplete(completed))
        try await h.repository.perform(reopen)
        let applied = try await h.repository.performCompletion(plan, ifUnchangedSince: expected)
        #expect(!applied)
        #expect(try await h.task(child.id)?.isCompleted == false)
        #expect(try await h.repository.commandSyncStateSnapshot(plan.id) == .unknown)
    }

    @Test(
        "Stopped between the subtasks and synced meanwhile: a relaunch sends each completion once (audit 4)",
        .timeLimit(.minutes(1)), arguments: StoreKind.allCases, [false, true])
    func resumesAfterStop(kind: StoreKind, reopened: Bool) async throws {
        let now = Fixtures.referenceDate
        let parent = TaskItem(
            id: "open-task", title: "Call the plumber", due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
            createdAt: now.addingTimeInterval(-86_400))
        let children = ["child-a", "child-b"].enumerated().map { index, id in
            TaskItem(
                id: TaskID(id), title: "Subtask \(index + 1)", parentID: parent.id, createdAt: parent.createdAt,
                position: Double(index + 1))
        }
        let h = try await Harness(kind, tasks: [parent] + children)
        for task in [parent] + children { h.server.seed(task) }
        let container = folder()
        let ledger = container.url.appendingPathComponent("Account/intake-ledger.json")
        defer { try? FileManager.default.removeItem(at: container.url) }
        let completion = ExtensionCommand(
            accountID: account, action: .complete(parent.id), issuedAt: now, source: .widget)
        try container.enqueue(completion)

        // The app is ended while it takes the completion in, before child-b's write...
        let gate = HeldWrites(before: "child-b")
        let running = Task {
            await ExtensionCommandIntake(
                container: container, accountID: account, repository: HeldRepository(base: h.repository, gate: gate),
                ledgerFile: ledger, now: { now }
            ).takeIn()
        }
        await gate.reached()
        running.cancel()
        await gate.release()
        _ = await running.value
        // ...after what it stored was sent: the outbox no longer knows those commands.
        await h.repository.flush()
        #expect(ops(h.server, parent.id, "completed_at").count == 1)
        #expect(ops(h.server, "child-a", "completed_at").count == 1)

        if reopened {
            try await h.repository.perform(.complete(children[1], at: now.addingTimeInterval(1)))
            await h.repository.flush()
            let completed = try #require(try await h.task("child-b"))
            let reopen = try #require(Command.uncomplete(completed))
            try await h.repository.perform(reopen)
            await h.repository.flush()
        }

        let relaunched = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        let report = await ExtensionCommandIntake(
            container: container, accountID: account, repository: relaunched, ledgerFile: ledger, now: { now }
        ).takeIn()
        #expect((reopened ? report.alreadyTakenIn : report.stored) == [completion.id])
        await relaunched.flush()
        for id in [parent.id, "child-a", "child-b"] as [TaskID] {
            let manuallyReopened = reopened && id == "child-b"
            #expect(ops(h.server, id, "completed_at").count == (manuallyReopened ? 2 : 1))
            #expect(try await h.task(id)?.isCompleted == !manuallyReopened)
        }
        #expect(container.queuedCommands().isEmpty)
    }
}

/// Pauses a write until the test cancels the intake, simulating a process exit.
private actor HeldWrites {
    private let task: TaskID
    private var hasArrival = false
    private var watchers: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    init(before task: TaskID) {
        self.task = task
    }

    func pass(_ command: Command) async {
        guard command.taskID == task else { return }
        hasArrival = true
        for watcher in watchers { watcher.resume() }
        watchers.removeAll()
        await withCheckedContinuation { held.append($0) }
    }

    func release() {
        for writer in held { writer.resume() }
        held.removeAll()
    }

    func reached() async {
        guard !hasArrival else { return }
        await withCheckedContinuation { watchers.append($0) }
    }
}

/// A live repository whose writes first pass ``HeldWrites``.
private struct HeldRepository: Repository {
    let base: LiveRepository
    let gate: HeldWrites

    func completionRevisions(of ids: [TaskID]) async throws -> [TaskID: CompletionRevision] {
        try await base.completionRevisions(of: ids)
    }

    func perform(_ command: Command) async throws -> CommandID {
        await gate.pass(command)
        try Task.checkCancellation()
        return try await base.perform(command)
    }

    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { try await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        try await base.commandSyncStateSnapshot(id)
    }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
}
