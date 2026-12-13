import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The number of open tasks in each project, for the counts next to projects in the
/// Mac sidebar. Follows the project list, observing each project's tasks while it
/// exists: the count is the number of tasks the project's screen lists, deferred and
/// Someday ones included, the same as ``OpenTaskCounts/projects`` on iPhone (issue #152).
@Observable
@MainActor
public final class ProjectCountsModel {
    /// Open tasks per project. A project is missing until its first snapshot arrives.
    public private(set) var counts: [ProjectID: Int] = [:]

    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private var observers: [ProjectID: Task<Void, Never>] = [:]

    public init(repository: any Repository) {
        self.repository = repository
    }

    /// The number of open tasks in `id`, `nil` while unknown.
    public func count(for id: ProjectID) -> Int? {
        counts[id]
    }

    /// Observes the projects and their tasks until the calling task is cancelled.
    public func run() async {
        for await projects in repository.projects() {
            let ids = Set(projects.map(\.id))
            for (id, observer) in observers where !ids.contains(id) {
                observer.cancel()
                observers[id] = nil
                counts[id] = nil
            }
            for id in projects.map(\.id) where observers[id] == nil {
                observers[id] = Task { await self.observe(id) }
            }
        }
        for observer in observers.values {
            observer.cancel()
        }
        observers = [:]
    }

    private func observe(_ id: ProjectID) async {
        for await tasks in repository.project(id) {
            guard !Task.isCancelled else { return }
            counts[id] = tasks.count
        }
    }
}
