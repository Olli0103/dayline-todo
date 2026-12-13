import Foundation
import Synchronization
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let parent = T.longTitle.en
private let boxes = T.labelBoxes.en

/// `base`, except that the first subscription to ``keepsOpenSubtasks()`` is a stream the
/// test feeds by hand (``late``), to deliver a value that was read before a write of the
/// switch after that write. Later subscriptions are `base`'s.
private final class LateValueRepository: Repository {
    let base: FixtureRepository
    let late: AsyncStream<Bool>.Continuation
    private let lateStream: AsyncStream<Bool>
    private let subscriptionCount = Mutex(0)

    init(_ base: FixtureRepository) {
        self.base = base
        (lateStream, late) = AsyncStream.makeStream(of: Bool.self)
    }

    var subscriptions: Int { subscriptionCount.withLock { $0 } }

    func keepsOpenSubtasks() -> AsyncStream<Bool> {
        let first = subscriptionCount.withLock { count in
            count += 1
            return count == 1
        }
        return first ? lateStream : base.keepsOpenSubtasks()
    }

    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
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
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

/// Settings' "Complete subtasks with parent" (issue #148): the switch shows and writes the
/// account's `user_prefs.complete_subtasks`, and the completion cascade follows it as
/// upstream does; the "Complete the parent too?" offer does not depend on it (upstream
/// web/src/lib/subtasks.ts v1.15.0, `parentReadyToComplete`, reads no setting).
@Suite("Settings: Complete subtasks with parent")
@MainActor
struct CompleteSubtasksSettingTests {
    @Test("On by default; off keeps a parent's open subtasks, on again completes them")
    func switchDrivesTheCascade() async throws {
        let repository = makeRepository()
        let settings = SettingsModel(repository: repository, platform: .iPhone)
        let follow = Task { await settings.followCompleteSubtasks() }
        defer { follow.cancel() }
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(settings.completesSubtasksWithParent, "On, as in the web app")

        await settings.setCompletesSubtasksWithParent(false).value
        #expect(settings.completesSubtasksWithParent == false)
        #expect(await repository.currentKeepsOpenSubtasks(), "Written as the account's choice")
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(parent) as TaskItem?)))
        #expect(await repository.task(parent)?.isCompleted == true)
        #expect(await repository.task(boxes)?.isCompleted == false, "The open subtask is kept")
        await lists.undo.undo()
        #expect(await repository.task(parent)?.isCompleted == false, "Undo reopens the parent")

        await settings.setCompletesSubtasksWithParent(true).value
        #expect(await repository.currentKeepsOpenSubtasks() == false)
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(parent) as TaskItem?)))
        #expect(await repository.task(boxes)?.isCompleted == true, "Completed with its parent")
    }

    @Test("The switch follows a change made in the web app or on another device")
    func followsChanges() async throws {
        let repository = makeRepository()
        let settings = SettingsModel(repository: repository, platform: .mac)
        let follow = Task { await settings.followCompleteSubtasks() }
        defer { follow.cancel() }

        await repository.setKeepsOpenSubtasks(true)
        #expect(await eventually { settings.completesSubtasksWithParent == false })
        await repository.setKeepsOpenSubtasks(false)
        #expect(await eventually { settings.completesSubtasksWithParent })
    }

    @Test("A value read before the switch was written does not turn it back")
    func lateValueDoesNotRevertTheSwitch() async throws {
        let repository = LateValueRepository(makeRepository())
        await repository.base.setKeepsOpenSubtasks(true)
        let settings = SettingsModel(repository: repository, platform: .iPhone)
        let follow = Task { await settings.followCompleteSubtasks() }
        defer { follow.cancel() }
        #expect(await eventually { repository.subscriptions == 1 })
        repository.late.yield(true)
        #expect(await eventually { settings.completesSubtasksWithParent == false }, "Off, as the account says")

        await settings.setCompletesSubtasksWithParent(true).value
        #expect(await repository.base.currentKeepsOpenSubtasks() == false)
        // Read before the write, delivered after it: dropped, and the setting read again.
        repository.late.yield(true)
        #expect(await eventually { repository.subscriptions >= 2 }, "Subscribed again after the write")
        #expect(await staysTrue { settings.completesSubtasksWithParent }, "The switch stays on")

        // A change made elsewhere afterwards still shows.
        await repository.base.setKeepsOpenSubtasks(true)
        #expect(await eventually { settings.completesSubtasksWithParent == false })
    }

    @Test("With open subtasks kept, completing the last open subtask still offers the parent")
    func offerDoesNotDependOnTheSwitch() async throws {
        let repository = makeRepository()
        await repository.setKeepsOpenSubtasks(true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }

        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(boxes) as TaskItem?)))
        #expect(lists.parentOffer.offer?.parent.id == parent)
        #expect(await repository.task(parent)?.isCompleted == false, "Never completed automatically")
    }
}
