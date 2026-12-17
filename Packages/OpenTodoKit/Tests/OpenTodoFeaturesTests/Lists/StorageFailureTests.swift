import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let parent = T.longTitle.en
private let child = T.labelBoxes.en

/// This device's storage fails on demand: reading the tasks in `unreadable`, reading at all,
/// or writing. Everything else goes to `base`.
private final class FailingStorageRepository: Repository {
    let base: FixtureRepository
    struct Faults {
        var unreadable: Set<TaskID> = []
        var failsReads = false
        var failsWrites = false
    }
    let faults = Mutex(Faults())
    let readRetries = Mutex(0)
    private let health = AsyncStream.makeStream(of: LocalDataHealth.self)

    init(_ base: FixtureRepository) { self.base = base }

    private func checkRead(_ id: TaskID? = nil) throws {
        try faults.withLock { faults in
            if faults.failsReads || id.map(faults.unreadable.contains) == true {
                throw LocalStoreError.corruptValue("synthetic")
            }
        }
    }

    func report(_ value: LocalDataHealth) { health.continuation.yield(value) }
    func localDataHealth() -> AsyncStream<LocalDataHealth> { health.stream }
    func retryLocalReads() { readRetries.withLock { $0 += 1 } }

    func currentTask(_ id: TaskID) async throws -> TaskItem? {
        try checkRead(id)
        return await base.task(id)
    }
    func currentSubtasks(of taskID: TaskID) async throws -> [TaskItem] {
        try checkRead(taskID)
        return try await base.currentSubtasks(of: taskID)
    }
    func currentProjects() async throws -> [Project] {
        try checkRead()
        return try await base.currentProjects()
    }
    func currentSections(_ projectID: ProjectID) async throws -> [ProjectSection] {
        try checkRead()
        return try await base.currentSections(projectID)
    }

    func perform(_ command: Command) async throws -> CommandID {
        if faults.withLock({ $0.failsWrites }) { throw LocalStoreError.corruptValue("synthetic") }
        return try await base.perform(command)
    }

    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func completedTaskCounts() -> AsyncStream<[ProjectID: Int]> { base.completedTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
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
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

/// A failure of this device's storage is named as one and offers Retry; it is neither "the
/// task changed in the meantime" nor silence, and nothing is written from half a read.
@Suite("Storage failures: accurate reason and Retry")
@MainActor
struct StorageFailureTests {
    private func make() -> (TaskLists, FailingStorageRepository, FixtureRepository) {
        let base = makeRepository()
        let repository = FailingStorageRepository(base)
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { now }, calendar: Fixtures.referenceCalendar)
        return (lists, repository, base)
    }

    @Test("Reasons: the storage is retryable and not a conflict")
    func reasons() {
        #expect(WriteFailure.Reason(LocalStoreError.corruptValue("x")) == .storage)
        #expect(WriteFailure.Reason.storage.isRetryable)
        #expect(WriteFailure.Reason(CommandError.alreadyUndone("c")) == .conflict)
        #expect(!WriteFailure.Reason.conflict.isRetryable)
    }

    @Test("A write the storage refused is kept and stored by Retry")
    func write() async throws {
        let (lists, repository, base) = make()
        let task = try #require(await base.task(T.buyMilk.en))
        repository.faults.withLock { $0.failsWrites = true }
        #expect(await lists.setPriority([task], 1) == false)
        let failure = try #require(lists.undo.failure)
        #expect(failure.reason == .storage && failure.canRetry)

        repository.faults.withLock { $0.failsWrites = false }
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await base.task(T.buyMilk.en)?.priority == 1)
    }

    enum Cascade: CaseIterable { case complete, delete, move }

    @Test("A subtree that can't be read: nothing is written, and Retry makes the whole change",
        arguments: Cascade.allCases)
    func cascade(_ cascade: Cascade) async throws {
        let (lists, repository, base) = make()
        let task = try #require(await base.task(parent))
        repository.faults.withLock { $0.unreadable = [child] }
        let perform: @MainActor () async -> Bool = {
            switch cascade {
            case .complete: await lists.undo.complete(task, at: now)
            case .delete: await lists.delete(task)
            case .move: await lists.move(task, toProject: P.work.en)
            }
        }
        #expect(await perform() == false)
        #expect(await base.pendingCommands().isEmpty, "Not the parent alone either")
        let failure = try #require(lists.undo.failure)
        #expect(failure.reason == .storage && failure.canRetry)
        #expect(failure.changeCount == 1)

        // Still failing: the change stays for another try.
        await lists.undo.retry()
        #expect(lists.undo.failure?.reason == .storage)
        #expect(await base.pendingCommands().isEmpty)

        repository.faults.withLock { $0.unreadable = [] }
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        for id in [parent, child] {
            let stored = try #require(await base.task(id))
            switch cascade {
            case .complete: #expect(stored.completedAt == now)
            case .delete: #expect(stored.deletedAt == now)
            case .move: #expect(stored.projectID == P.work.en)
            }
        }
        #expect(lists.undo.toast != nil)
        await lists.undo.undo()
        for id in [parent, child] {
            let stored = try #require(await base.task(id))
            #expect(!stored.isCompleted && !stored.isDeleted && stored.projectID == P.home.en, "One Undo for all")
        }
    }

    @Test("Doing it again by hand clears the failure, so Retry can't do it twice")
    func repeatedByHand() async throws {
        let (lists, repository, base) = make()
        let task = try #require(await base.task(parent))
        repository.faults.withLock { $0.unreadable = [child] }
        #expect(await lists.delete(task) == false)
        repository.faults.withLock { $0.unreadable = [] }
        #expect(await lists.delete(task))
        #expect(lists.undo.failure == nil)
    }

    @Test("In a bulk action the readable tasks are written and the others kept for Retry")
    func bulk() async throws {
        let (lists, repository, base) = make()
        let tasks = [try #require(await base.task(T.buyMilk.en)), try #require(await base.task(parent))]
        repository.faults.withLock { $0.unreadable = [child] }
        let outcome = await lists.completeAll(tasks)
        #expect(outcome == BulkOutcome(changed: 1, failed: 1))
        #expect(await base.task(T.buyMilk.en)?.isCompleted == true)
        #expect(await base.task(parent)?.isCompleted == false)
        #expect(lists.undo.toast?.action == .completed(title: tasks[0].title))
        guard case let .subtrees(changes, units, action) = lists.undo.failure?.operation else {
            Issue.record("The unread task is kept")
            return
        }
        #expect(changes.map(\.task.id) == [parent] && units.isEmpty)
        #expect(action == .completed(title: tasks[1].title))

        repository.faults.withLock { $0.unreadable = [] }
        await lists.undo.retry()
        #expect(await base.task(parent)?.isCompleted == true)
        #expect(await base.task(child)?.isCompleted == true)
        #expect(lists.undo.failure == nil)
    }

    @Test("Reads and writes failing in one bulk action are one failure, and one Retry makes both")
    func bulkMixed() async throws {
        let (lists, repository, base) = make()
        let tasks = [try #require(await base.task(T.buyMilk.en)), try #require(await base.task(parent))]
        repository.faults.withLock { faults in
            faults.unreadable = [child]
            faults.failsWrites = true
        }
        #expect(await lists.deleteAll(tasks) == BulkOutcome(failed: 2))
        #expect(lists.undo.failure?.changeCount == 2)
        repository.faults.withLock { $0 = .init() }
        await lists.undo.retry()
        for id in [T.buyMilk.en, parent, child] { #expect(await base.task(id)?.isDeleted == true) }
        #expect(lists.undo.failure == nil)
    }

    @Test("Quick Add: an unreadable project list is a storage failure, not an unavailable project")
    func quickAdd() async throws {
        let (lists, repository, base) = make()
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: Fixtures.referenceCalendar, now: { now })
        model.present(in: .project(P.home.en))
        model.title = "Synthetic task"
        repository.faults.withLock { $0.failsReads = true }
        #expect(await model.save() == false)
        #expect(model.failure == .storage)
        #expect(model.draft.title == "Synthetic task", "The draft is kept")
        repository.faults.withLock { $0.failsReads = false }
        #expect(await model.save())
        #expect(await base.allTasks().contains { $0.title == "Synthetic task" && $0.projectID == P.home.en })
    }

    @Test("A completion queued by a widget stays queued while the task can't be read")
    func extensionIntake() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StorageFailureTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        let (_, repository, base) = make()
        let intake = ExtensionCommandIntake(
            container: container, accountID: "a", repository: repository,
            ledgerFile: root.appendingPathComponent("ledger.json"), now: { now })
        let command = ExtensionCommand(accountID: "a", action: .complete(T.buyMilk.en), issuedAt: now, source: .widget)
        try container.enqueue(command)

        repository.faults.withLock { $0.unreadable = [T.buyMilk.en] }
        #expect(await intake.takeIn().stored.isEmpty)
        #expect(container.queuedCommands().map(\.id) == [command.id])
        repository.faults.withLock { $0.unreadable = [] }
        #expect(await intake.takeIn().stored == [command.id])
        #expect(await base.task(T.buyMilk.en)?.isCompleted == true)
    }

    // MARK: The lists' notice

    @Test("Failing reads show a notice with Retry until they work")
    func readFailedNotice() async {
        let (lists, repository, _) = make()
        let run = Task { await lists.status.run() }
        defer { run.cancel() }
        #expect(lists.status.localDataNotice == nil)
        repository.report(LocalDataHealth(isReadFailing: true))
        #expect(await eventually { lists.status.localDataNotice == .readFailed })
        lists.status.act(on: .readFailed)
        #expect(repository.readRetries.withLock { $0 } == 1)
        #expect(lists.status.localDataNotice == .readFailed, "Only a working read clears it")
        repository.report(.healthy)
        #expect(await eventually { lists.status.localDataNotice == nil })
    }

    @Test("Damaged tasks show their number; dismissed, only more of them show it again")
    func unreadableNotice() async {
        let (lists, repository, _) = make()
        let run = Task { await lists.status.run() }
        defer { run.cancel() }
        repository.report(LocalDataHealth(unreadableTaskCount: 2))
        #expect(await eventually { lists.status.localDataNotice == .unreadable(taskCount: 2) })
        lists.status.act(on: .unreadable(taskCount: 2))
        #expect(lists.status.localDataNotice == nil)
        repository.report(LocalDataHealth(unreadableTaskCount: 1))
        #expect(await staysTrue { lists.status.localDataNotice == nil })
        repository.report(LocalDataHealth(unreadableTaskCount: 3))
        #expect(await eventually { lists.status.localDataNotice == .unreadable(taskCount: 3) })
    }

    // MARK: Completed counts

    @Test("Open and completed counts arrive on their own and neither clears the other")
    func counts() async throws {
        let (lists, _, base) = make()
        let model = OpenCountsModel(repository: base)
        let run = Task { await model.run() }
        defer { run.cancel() }
        let completed = OpenTaskCounts.completedByProject(await base.allTasks())
        #expect(await eventually { model.counts.completedProjects == completed && model.counts.inbox > 0 })
        let inbox = model.counts.inbox
        _ = await lists.undo.complete(try #require(await base.task(T.buyMilk.en)), at: now)
        #expect(await eventually { model.counts.inbox != inbox || model.counts.completedProjects != completed })
        #expect(model.counts.completedProjects != nil)
    }
}
