import Foundation
import Synchronization
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let parent = T.longTitle.en
private let boxes = T.labelBoxes.en
private let now = Fixtures.referenceDate

/// `base`, counting the streams of ``task(_:)`` and ``subtasks(of:)`` that someone still
/// reads.
private final class StreamCountingRepository: Repository {
    let base: FixtureRepository
    private let reading = Mutex(0)

    init(_ base: FixtureRepository) {
        self.base = base
    }

    /// The streams of ``task(_:)`` and ``subtasks(of:)`` that have not finished.
    var openStreams: Int { reading.withLock { $0 } }

    private func counted<Element: Sendable>(_ stream: AsyncStream<Element>) -> AsyncStream<Element> {
        reading.withLock { $0 += 1 }
        let (counted, continuation) = AsyncStream.makeStream(of: Element.self)
        let forwarding = Task {
            for await element in stream { continuation.yield(element) }
            continuation.finish()
        }
        continuation.onTermination = { [self] _ in
            forwarding.cancel()
            reading.withLock { $0 -= 1 }
        }
        return counted
    }

    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { counted(base.task(id)) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { counted(base.subtasks(of: taskID)) }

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

/// "Complete the parent too?" (issue #148) is let go with the lists that own it (VC-1):
/// while it makes an offer it follows the parent and its subtasks through streams that
/// never end, and those must not keep it alive.
@Suite("The parent completion offer's lifetime")
@MainActor
struct ParentCompletionOfferLifetimeTests {
    @Test("An offer let go while it follows its parent is released, and stops reading the parent and its subtasks")
    func releasedWhileFollowing() async throws {
        let data = Fixtures.sample(.english)
        let fixtures = FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar, now: { now })
        let repository = StreamCountingRepository(fixtures)
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), now: { now })
        var model: ParentCompletionOffer? = ParentCompletionOffer(repository: repository, undo: undo, now: { now })
        weak let released = model

        let subtask = try #require(await fixtures.task(boxes) as TaskItem?)
        _ = try await repository.perform(.complete(subtask, at: now))
        await model?.subtaskCompleted(subtask)
        #expect(model?.offer?.parent.id == parent)

        // The offer follows its parent: it keeps the parent's title current.
        let stored = try #require(await fixtures.task(parent) as TaskItem?)
        var renamed = stored
        renamed.title = "Renamed parent"
        _ = try await repository.perform(try #require(Command.update(stored, to: renamed)))
        #expect(await eventually { model?.offer?.parent.title == "Renamed parent" })
        #expect(await eventually { repository.openStreams == 2 }, "The parent and its subtasks")

        model = nil
        // At most a value the follower is handling right now holds it, for that value only.
        #expect(await eventually { released == nil }, "Only its owner holds the offer")
        #expect(await eventually { repository.openStreams == 0 }, "The follower ends with the offer")
    }
}
