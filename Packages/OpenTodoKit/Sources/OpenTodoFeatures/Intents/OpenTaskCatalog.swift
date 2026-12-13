import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Every open task the lists show, with the projects, as one snapshot.
public struct OpenTaskSnapshot: Hashable, Sendable {
    /// Open tasks, each once, by ID.
    public var tasks: [TaskItem]
    public var projects: [Project]

    public init(tasks: [TaskItem], projects: [Project]) {
        self.tasks = tasks
        self.projects = projects
    }
}

/// The eligible open tasks for Spotlight (WP-50): every open task a list shows. A task
/// assigned to someone else is left out while "Show tasks assigned to others" is off
/// (``OthersTasksFilter``, issue #334).
public enum OpenTaskCatalog {
    /// Spotlight's account-wide feed. Fixture repositories can use their existing list
    /// streams in tests. The signed-in app always uses the store projection.
    package static func items(of repository: any Repository) -> AsyncStream<[TaskSummary]> {
        if let live = repository.unscoped as? LiveRepository {
            return LatestValues.combine(live.spotlightTasks(), OthersTasksFilter.updates(of: repository)) {
                items, filter in items.filter { !filter.hides($0) }
            }
        }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                var last: [TaskSummary]?
                for await snapshot in snapshots(of: repository) {
                    let items = SpotlightTaskSet.items(of: snapshot)
                    guard items != last else { continue }
                    last = items
                    continuation.yield(items)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The list-backed snapshot used by fixture repositories. It waits for the Inbox,
    /// Today, Upcoming and every listed project to answer before emitting.
    public static func snapshots(of repository: any Repository) -> AsyncStream<OpenTaskSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: OpenTaskSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let state = CatalogState(repository: repository, continuation: continuation)
        let driver = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await tasks in repository.inbox() { await state.set(.inbox, tasks) }
                }
                group.addTask {
                    for await buckets in repository.today() { await state.set(.today, buckets.all) }
                }
                group.addTask {
                    for await days in repository.upcoming() { await state.set(.upcoming, days.flatMap(\.tasks)) }
                }
                group.addTask {
                    // Not the archived ones: their tasks are not in the index (issue #418).
                    for await projects in repository.projects() { await state.setProjects(projects.active) }
                }
                group.addTask {
                    for await filter in OthersTasksFilter.updates(of: repository) { await state.setFilter(filter) }
                }
            }
        }
        continuation.onTermination = { _ in
            driver.cancel()
            Task { await state.stop() }
        }
        return stream
    }
}

/// The latest answer of each query behind ``OpenTaskCatalog``.
private actor CatalogState {
    enum List: Hashable {
        case inbox, today, upcoming
        case project(ProjectID)
    }

    private let repository: any Repository
    private let continuation: AsyncStream<OpenTaskSnapshot>.Continuation
    private var lists: [List: [TaskItem]] = [:]
    private var projects: [Project]?
    private var filter: OthersTasksFilter?
    private var projectQueries: [ProjectID: Task<Void, Never>] = [:]
    private var last: OpenTaskSnapshot?
    private var isStopped = false

    init(repository: any Repository, continuation: AsyncStream<OpenTaskSnapshot>.Continuation) {
        self.repository = repository
        self.continuation = continuation
    }

    func set(_ list: List, _ tasks: [TaskItem]) {
        if case let .project(id) = list, projectQueries[id] == nil { return }
        lists[list] = tasks
        send()
    }

    /// Starts a query for each new project and stops those of projects that are gone.
    func setProjects(_ projects: [Project]) {
        guard !isStopped else { return }
        self.projects = projects
        let ids = Set(projects.map(\.id))
        for (id, query) in projectQueries where !ids.contains(id) {
            query.cancel()
            projectQueries[id] = nil
            lists[.project(id)] = nil
        }
        for id in ids where projectQueries[id] == nil {
            let repository = repository
            projectQueries[id] = Task { [weak self] in
                for await tasks in repository.project(id) {
                    await self?.set(.project(id), tasks)
                }
            }
        }
        send()
    }

    func setFilter(_ filter: OthersTasksFilter) {
        self.filter = filter
        send()
    }

    func stop() {
        isStopped = true
        for query in projectQueries.values { query.cancel() }
        projectQueries = [:]
    }

    private func send() {
        guard !isStopped, let projects, let filter,
            lists[.inbox] != nil, lists[.today] != nil, lists[.upcoming] != nil,
            projectQueries.keys.allSatisfy({ lists[.project($0)] != nil })
        else { return }
        var byID: [TaskID: TaskItem] = [:]
        for tasks in lists.values {
            for task in tasks where !task.isCompleted && !task.isDeleted && !filter.hides(task) {
                byID[task.id] = task
            }
        }
        let snapshot = OpenTaskSnapshot(tasks: byID.values.sorted { $0.id < $1.id }, projects: projects)
        guard snapshot != last else { return }
        last = snapshot
        continuation.yield(snapshot)
    }
}
