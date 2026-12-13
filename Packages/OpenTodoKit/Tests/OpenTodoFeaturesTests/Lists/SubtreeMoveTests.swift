import Foundation
import Synchronization
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let home = P.home.en
private let work = P.work.en
private let longName = Fixtures.SampleSection.longName.id(.english)
private let parent = T.longTitle.en
private let boxes = T.labelBoxes.en

/// The sample's `longTitle` (Home) with a deeper tree: `labelBoxes` (open) with "tape" below
/// it, in Home's section "long-name"; "done", completed; "someday", parked in Someday.
private func treeData() -> FixtureDataset {
    var data = Fixtures.sample(.english)
    let now = Fixtures.referenceDate
    var tape = TaskItem(
        id: "tape", title: "Buy tape", projectID: home, sectionID: longName, parentID: boxes, createdAt: now,
        position: 1)
    tape.priority = 2
    var done = TaskItem(id: "done", title: "Find boxes", projectID: home, parentID: parent, createdAt: now, position: 1)
    done.completedAt = now
    var someday = TaskItem(
        id: "someday", title: "Label the garage", projectID: home, parentID: parent, createdAt: now, position: 9_000)
    someday.start = .someday
    data.tasks += [tape, done, someday]
    return data
}

private let subtree: [TaskID] = ["done", boxes, "tape", "someday"]

/// Writes fail for the tasks in ``failing``, once each; everything else goes to `base`.
private final class FailingRepository: Repository {
    let base: FixtureRepository
    private let failing: Mutex<Set<TaskID>>

    init(_ base: FixtureRepository, failingOnce: Set<TaskID>) {
        self.base = base
        self.failing = Mutex(failingOnce)
    }

    func perform(_ command: Command) async throws -> CommandID {
        if failing.withLock({ $0.remove(command.taskID) != nil }) { throw AppError.timeout() }
        return try await base.perform(command)
    }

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
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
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

/// Moving a parent to another project moves its subtree along, as per-task commands in one
/// undo step (issue #125; docs/server-contract.md "Nesting and sections": the server does
/// not cascade, and a subtask must be in its parent's project).
@Suite("Moving a task with its subtree")
@MainActor
struct SubtreeMoveTests {
    let repository: FixtureRepository = {
        let data = treeData()
        return FixtureRepository(
            projects: data.projects, tasks: data.tasks, sections: data.sections, labels: data.labels,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }()

    /// The models of one window on `repository`, observing, once the project names are
    /// known (the undo toast names the project).
    private func lists(on repository: any Repository) async -> (TaskLists, Task<Void, Never>) {
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
            calendar: Fixtures.referenceCalendar)
        let run = Task { await lists.run() }
        #expect(await eventually { lists.projects.hasLoaded })
        return (lists, run)
    }

    /// `"id: project / section / parent"` of the parent and every task of its subtree.
    private func placements(in repository: FixtureRepository) async -> [String] {
        var result: [String] = []
        for id in [parent] + subtree {
            let task = await repository.task(id)
            let fields = [task?.projectID?.rawValue, task?.sectionID?.rawValue, task?.parentID?.rawValue]
            result.append("\(id): " + fields.map { $0 ?? "-" }.joined(separator: " / "))
        }
        return result
    }

    private func expected(project: ProjectID?, tapeSection: SectionID? = nil) -> [String] {
        let p = project?.rawValue ?? "-"
        return [
            "\(parent): \(p) / - / -",
            "done: \(p) / - / \(parent)",
            "\(boxes): \(p) / - / \(parent)",
            "tape: \(p) / \(tapeSection?.rawValue ?? "-") / \(boxes)",
            "someday: \(p) / - / \(parent)",
        ]
    }

    @Test("The whole subtree, at any depth and completed or parked, moves along in one undo step; redo too")
    func moveUndoRedo() async throws {
        let (lists, run) = await lists(on: repository)
        defer { run.cancel() }
        let before = await placements(in: repository)
        #expect(before == expected(project: home, tapeSection: longName))

        let task = try #require(await repository.task(parent))
        #expect(await lists.move(task, toProject: work))
        #expect(await placements(in: repository) == expected(project: work), "Sections stay in the old project")
        #expect(await repository.task("tape")?.priority == 2, "Only the placement changes")
        let toast = try #require(lists.undo.toast)
        #expect(toast.action == .moved(projectName: "Work"))

        // Undo, then redo: each is one step for the whole tree.
        let inverse = try #require(await lists.undo.revert(toast.id, action: toast.action))
        #expect(await placements(in: repository) == before)
        #expect(await lists.undo.revert(inverse, action: toast.action, isRedo: true) != nil)
        #expect(await placements(in: repository) == expected(project: work))
        #expect(lists.undo.failure == nil)
    }

    @Test("Out of every project: the subtree leaves the project too")
    func moveOutOfProjects() async throws {
        let (lists, run) = await lists(on: repository)
        defer { run.cancel() }
        let task = try #require(await repository.task(parent))
        #expect(await lists.move(task, toProject: nil))
        #expect(await placements(in: repository) == expected(project: nil))
        #expect(lists.undo.toast?.action == .moved(projectName: nil))
        await lists.undo.undo()
        #expect(await placements(in: repository) == expected(project: home, tapeSection: longName))
    }

    @Test("Within the same project the subtasks stay where they are")
    func sameProject() async throws {
        let (lists, run) = await lists(on: repository)
        defer { run.cancel() }
        // A subtask moved to its project's top level takes nobody along.
        let task = try #require(await repository.task(boxes))
        #expect(await lists.move(task, toProject: home))
        #expect(await repository.task(boxes)?.parentID == nil)
        #expect(await repository.task("tape")?.parentID == boxes)
        #expect(await repository.task("tape")?.sectionID == longName)

        // A parent moved to a section of its project keeps its subtasks.
        let detail = lists.detailModel(parent)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.sections.count == 1 })
        await detail.moveToSection(longName)
        #expect(await repository.task(parent)?.sectionID == longName)
        #expect(await repository.task("done")?.sectionID == nil)
        #expect(await repository.task("done")?.parentID == parent)
    }

    @Test("The detail's Project change moves the subtree; its checklist follows; undo restores it")
    func detailMove() async throws {
        let (lists, run) = await lists(on: repository)
        defer { run.cancel() }
        let detail = lists.detailModel(parent)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && lists.projects.hasLoaded })
        #expect(await eventually { detail.subtasks.map(\.id) == ["done", boxes, "someday"] })

        await detail.moveToProject(work)
        #expect(await placements(in: repository) == expected(project: work))
        #expect(await eventually { detail.projectName == "Work" })
        #expect(await staysTrue { detail.subtasks.map(\.id) == ["done", boxes, "someday"] })
        #expect(detail.subtasks.allSatisfy { $0.projectID == work })

        await lists.undo.undo()
        #expect(await placements(in: repository) == expected(project: home, tapeSection: longName))
        #expect(await eventually { detail.task?.projectID == home })
    }

    @Test("A write that fails in the middle: the others are stored as one step, Retry stores it")
    func failureInTheMiddle() async throws {
        let failing = FailingRepository(repository, failingOnce: ["tape"])
        let (lists, run) = await lists(on: failing)
        defer { run.cancel() }
        let task = try #require(await repository.task(parent))

        #expect(await lists.move(task, toProject: work) == false)
        var placed = expected(project: work)
        placed[3] = "tape: \(home.rawValue) / \(longName.rawValue) / \(boxes)"
        #expect(await placements(in: repository) == placed, "Everything but the failed write is stored")
        let failure = try #require(lists.undo.failure)
        #expect(failure.canRetry)
        guard case let .perform(command, action) = failure.operation else {
            Issue.record("The failed move is kept for Retry")
            return
        }
        #expect(command.taskID == "tape")
        #expect(action == .moved(projectName: "Work"))

        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await placements(in: repository) == expected(project: work))
    }

    @Test("Retry after the parent's move failed moves the whole subtree, as one step (issue #136)")
    func retryParentMove() async throws {
        let failing = FailingRepository(repository, failingOnce: [parent])
        let (lists, run) = await lists(on: failing)
        defer { run.cancel() }
        let task = try #require(await repository.task(parent))

        #expect(await lists.move(task, toProject: work) == false)
        #expect(await placements(in: repository) == expected(project: home, tapeSection: longName))
        #expect(lists.undo.toast == nil, "Nothing was stored")
        let failure = try #require(lists.undo.failure)
        guard case let .performAll(commands, action, dependsOnFirst) = failure.operation else {
            Issue.record("The whole step is kept for Retry")
            return
        }
        #expect(commands.map(\.taskID) == [parent] + subtree)
        #expect(action == .moved(projectName: "Work"))
        #expect(dependsOnFirst)

        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await placements(in: repository) == expected(project: work), "Not only the parent")
        let toast = try #require(lists.undo.toast)
        #expect(await lists.undo.revert(toast.id, action: toast.action) != nil)
        #expect(await placements(in: repository) == expected(project: home, tapeSection: longName))
    }

    @Test("Undo after a failure in the middle reverts what was stored, so the tree is whole again")
    func undoAfterFailure() async throws {
        let failing = FailingRepository(repository, failingOnce: ["tape"])
        let (lists, run) = await lists(on: failing)
        defer { run.cancel() }
        let task = try #require(await repository.task(parent))
        #expect(await lists.move(task, toProject: work) == false)
        let toast = try #require(lists.undo.toast)
        #expect(await lists.undo.revert(toast.id, action: toast.action) != nil)
        #expect(await placements(in: repository) == expected(project: home, tapeSection: longName))
    }
}
