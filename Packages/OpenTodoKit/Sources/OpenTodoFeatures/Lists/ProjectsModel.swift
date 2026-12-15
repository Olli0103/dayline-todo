import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// A project in the Projects list, with its nesting depth (0 for top-level projects).
public struct ProjectRow: Identifiable, Hashable, Sendable {
    public var project: Project
    public var depth: Int

    public init(project: Project, depth: Int) {
        self.project = project
        self.depth = depth
    }

    public var id: ProjectID { project.id }
}

/// The Projects destination, and the project names every task row shows.
///
/// Projects are listed in the server's order, each sub-project right below its parent
/// (any depth). A project whose parent is unknown is shown at the top level, so it is
/// never hidden.
///
/// Archived projects (issue #418) are not in ``rows``: they are listed apart, in
/// ``archivedRows``, and are never offered as a place for a task. ``projects`` keeps
/// them, "so their names, colours and tasks still resolve" (upstream
/// web/src/lib/localData.ts v1.15.0).
@Observable
@MainActor
public final class ProjectsModel {
    /// All projects in list order, as the repository sends them, archived ones included.
    public private(set) var projects: [Project] = []
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false
    /// The projects that are not archived, in display order with their depth. A
    /// sub-project whose parent is archived is at the top level (upstream docs/sync.md
    /// v1.15.0, "Missing parents render at the top level").
    public private(set) var rows: [ProjectRow] = []
    /// The archived projects, by name as upstream's Archived tab lists them
    /// (docs/archived-projects.md v1.15.0), all at depth 0.
    public private(set) var archivedRows: [ProjectRow] = []
    /// The IDs of ``archivedRows``.
    public private(set) var archivedIDs: Set<ProjectID> = []

    public let status: StatusModel
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private var byID: [ProjectID: Project] = [:]

    public init(repository: any Repository, status: StatusModel) {
        self.repository = repository
        self.status = status
    }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: projects.isEmpty, status: status.status)
    }

    /// The project with `id`, if it exists.
    public func project(_ id: ProjectID) -> Project? {
        _ = projects  // Registers the dependency for observation.
        return byID[id]
    }

    /// The name of the project with `id`; `nil` for no project or an unknown one.
    public func name(for id: ProjectID?) -> String? {
        guard let id else { return nil }
        return project(id)?.name
    }

    /// Observes the projects until the calling task is cancelled.
    public func run() async {
        for await projects in repository.projects() {
            apply(projects)
        }
    }

    func apply(_ projects: [Project]) {
        byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.projects = projects
        rows = Self.hierarchy(of: projects.active)
        archivedRows = Self.archived(of: projects)
        let archived = Set(archivedRows.map(\.id))
        if archived != archivedIDs { archivedIDs = archived }
        hasLoaded = true
    }

    /// The archived projects of `projects` by name (ties in list order), flat.
    public static func archived(of projects: [Project]) -> [ProjectRow] {
        projects.archived
            .sorted { first, second in
                switch first.name.localizedStandardCompare(second.name) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: (first.position, first.id) < (second.position, second.id)
                }
            }
            .map { ProjectRow(project: $0, depth: 0) }
    }

    /// Projects depth-first: each project followed by its sub-projects, siblings in
    /// list order. Projects with an unknown parent, or caught in a parent cycle, are
    /// treated as top-level.
    public nonisolated static func hierarchy(of projects: [Project]) -> [ProjectRow] {
        hierarchy(inOrder: projects.sortedForList())
    }

    /// ``hierarchy(of:)`` with siblings in the order of `ordered`, for a custom order.
    nonisolated static func hierarchy(inOrder ordered: [Project]) -> [ProjectRow] {
        let ids = Set(ordered.map(\.id))
        var children: [ProjectID: [Project]] = [:]
        var roots: [Project] = []
        for project in ordered {
            if let parent = project.parentID, parent != project.id, ids.contains(parent) {
                children[parent, default: []].append(project)
            } else {
                roots.append(project)
            }
        }
        var rows: [ProjectRow] = []
        var visited: Set<ProjectID> = []
        func visit(_ project: Project, depth: Int) {
            guard visited.insert(project.id).inserted else { return }
            rows.append(ProjectRow(project: project, depth: depth))
            for child in children[project.id] ?? [] {
                visit(child, depth: depth + 1)
            }
        }
        for root in roots {
            visit(root, depth: 0)
        }
        // Projects only reachable through a cycle: show them flat at the end.
        for project in ordered where !visited.contains(project.id) {
            visit(project, depth: 0)
        }
        return rows
    }
}
