import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The Filters & Labels destination of one window: the built-in filters (``TaskFilter``)
/// and the labels, each with its open tasks and their number.
///
/// **Boundaries.** Everything comes from the window's ``TaskLists``, so it is one account's
/// (``TaskLists/owner``) and, through ``WorkspaceScopedRepository``, the chosen workspace's:
/// - Tasks of archived projects are in no filter and no label count; those projects are never
///   queried here (issue #418).
/// - Overdue, Due today and High priority leave out tasks assigned to others while "Show
///   tasks assigned to others" is off, as Today does. A label lists all its tasks, as its
///   screen does.
/// - Unassigned covers shared projects only, and is offered only where there is one.
/// - A task in a project the user may only view is listed but not changed
///   (``toggleCompletion(of:)``).
///
/// **High priority** is the union of the lists there are: Today, Upcoming with its planned
/// part, the Inbox, Assigned to me and every project. No query lists a parked (Someday) or
/// deferred task that has no project, so such a task can be missing; the screen says so.
///
/// Today, Upcoming, the Inbox, Assigned to me, the team and the projects are the window's
/// shared models, which ``TaskLists/run()`` observes. ``run()`` adds the labels' tasks and
/// the projects' tasks while the screen is shown.
@Observable
@MainActor
public final class FiltersAndLabelsModel {
    public let lists: TaskLists

    /// What the filters need of one project's open tasks.
    private struct ProjectTasks {
        var highPriority: [TaskItem]
        var unassigned: [TaskItem]
    }

    private let overview: ProjectsOverviewModel
    /// The workspace's projects that are not archived; `nil` until they have arrived.
    private var activeProjects: Set<ProjectID>?
    /// Missing until a project's first snapshot has arrived.
    private var projectTasks: [ProjectID: ProjectTasks] = [:]
    @ObservationIgnored private var observers: [ProjectID: Task<Void, Never>] = [:]
    @ObservationIgnored private let calendar: Calendar

    public init(lists: TaskLists, calendar: Calendar = .autoupdatingCurrent) {
        self.lists = lists
        self.calendar = calendar
        overview = lists.projectsOverviewModel()
    }

    // MARK: Labels

    /// The workspace's labels, in list order.
    public var labels: [TaskLabel] { overview.labels }

    public var hasLoadedLabels: Bool { overview.hasLoadedLabels }

    /// The open tasks carrying the label, `nil` until known.
    public func count(of label: LabelID) -> Int? { overview.labelCount(for: label) }

    // MARK: Filters

    /// The filters offered: Unassigned only while the workspace has a shared project that is
    /// not archived.
    public var filters: [TaskFilter] {
        TaskFilter.allCases.filter { $0 != .unassigned || !sharedProjects.isEmpty }
    }

    private var sharedProjects: [ProjectID] {
        (activeProjects ?? []).filter { lists.team.isShared($0) }
    }

    /// `true` once every list behind `filter` has arrived.
    public func hasLoaded(_ filter: TaskFilter) -> Bool {
        switch filter {
        case .overdue, .dueToday:
            lists.today.hasLoaded
        case .highPriority:
            lists.today.hasLoaded && lists.upcoming.hasLoaded && lists.inbox.hasLoaded && lists.assigned.hasLoaded
                && (activeProjects?.allSatisfy { projectTasks[$0] != nil } ?? false)
        case .unassigned:
            activeProjects != nil && sharedProjects.allSatisfy { projectTasks[$0] != nil }
        }
    }

    /// The open tasks of `filter`, `nil` until known.
    public func count(of filter: TaskFilter) -> Int? {
        hasLoaded(filter) ? tasks(in: filter).count : nil
    }

    /// The open tasks of `filter`. Overdue and Due today keep Today's order; High priority is
    /// by level, then by due date; Unassigned by due date, then priority.
    public func tasks(in filter: TaskFilter) -> [TaskItem] {
        switch filter {
        case .overdue:
            return lists.today.buckets.overdue
        case .dueToday:
            let today = lists.upcoming.today
            return lists.today.dayOrderRows.filter { TaskFilter.isDue($0, on: today) }
        case .highPriority:
            let listed =
                lists.today.tasks + lists.upcoming.tasks + lists.inbox.tasks + lists.assigned.tasks
                + projectTasks.values.flatMap(\.highPriority)
            let visible = lists.team.visible(open(listed).filter(TaskFilter.isHighPriority))
            let ordered = AssignedModel.ordered(visible, calendar: calendar)
            return Dictionary(grouping: ordered, by: \.priority).sorted { $0.key < $1.key }.flatMap(\.value)
        case .unassigned:
            let listed = sharedProjects.flatMap { projectTasks[$0]?.unassigned ?? [] }
            return AssignedModel.ordered(open(listed), calendar: calendar)
        }
    }

    /// Each open task once, without those of archived projects.
    private func open(_ tasks: [TaskItem]) -> [TaskItem] {
        var seen: Set<TaskID> = []
        return tasks.filter { task in
            !task.isCompleted && !task.isDeleted && !lists.team.isArchived(task.projectID)
                && seen.insert(task.id).inserted
        }
    }

    /// `true` when the filter leaves out tasks assigned to others right now.
    public func hidesOthersTasks(in filter: TaskFilter) -> Bool {
        filter != .unassigned && lists.team.offersOthersTasksSwitch && !lists.team.showsOthersTasks
    }

    // MARK: Screen states

    /// The overview's state. It is never ``ListPhase/empty``: filters without tasks and a
    /// workspace without labels are content. Without a synced copy it says why instead.
    public var phase: ListPhase {
        let isEmpty = labels.isEmpty && lists.projects.projects.isEmpty && lists.inbox.tasks.isEmpty
            && lists.today.tasks.isEmpty
        let phase = ListPhase(
            hasLoaded: hasLoadedLabels && activeProjects != nil, isEmpty: isEmpty, status: lists.status.status)
        return phase == .empty ? .content : phase
    }

    public func phase(of filter: TaskFilter) -> ListPhase {
        ListPhase(
            hasLoaded: hasLoaded(filter), isEmpty: tasks(in: filter).isEmpty, status: lists.status.status)
    }

    // MARK: Actions

    /// Completes the task with undo toast. Nothing in a project the user may only view.
    public func toggleCompletion(of task: TaskItem) async {
        guard !lists.team.isReadOnly(task) else { return }
        await lists.undo.toggleCompletion(of: task, playsFeedback: false)
    }

    // MARK: Observing

    /// Observes the labels' and the projects' tasks until the calling task is cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.overview.run() }
            group.addTask { await self.observeProjects() }
        }
    }

    private func observeProjects() async {
        for await projects in lists.repository.projects() {
            let ids = Set(projects.active.map(\.id))
            for (id, observer) in observers where !ids.contains(id) {
                observer.cancel()
                observers[id] = nil
            }
            projectTasks = projectTasks.filter { ids.contains($0.key) }
            activeProjects = ids
            for id in ids where observers[id] == nil {
                observers[id] = Task { await self.observeTasks(of: id) }
            }
        }
        for observer in observers.values { observer.cancel() }
        observers = [:]
    }

    private func observeTasks(of id: ProjectID) async {
        for await tasks in lists.repository.projectRows(id) {
            guard !Task.isCancelled else { return }
            projectTasks[id] = ProjectTasks(
                highPriority: tasks.filter(TaskFilter.isHighPriority),
                unassigned: tasks.filter { $0.assigneeID == nil })
        }
    }
}

extension TaskLists {
    /// A model for the Filters & Labels destination.
    public func filtersAndLabelsModel(calendar: Calendar = .autoupdatingCurrent) -> FiltersAndLabelsModel {
        FiltersAndLabelsModel(lists: self, calendar: calendar)
    }
}
