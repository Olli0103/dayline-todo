import Foundation
import OpenTodoModel

/// A row of the sidebar of the regular-width layout (an iPad, the iPhone Duo open; issue
/// #314): the lists the tab bar reaches, with the Projects tab's projects, labels and
/// Completed as rows of their own.
///
/// The sidebar and the tab bar share one ``NavigationState``, so folding and unfolding
/// keeps the list, the open task and the search text: a project is the Projects tab
/// with the project as the first route of its path, as when it was opened from the
/// Projects list.
public enum WideSidebarItem: Hashable, Sendable {
    case inbox
    case today
    case upcoming
    /// Assigned to me, under Upcoming while the account shares a project, as on the Mac
    /// (issue #334); on the iPhone it is a row of the Projects tab.
    case assigned
    case filters
    case reporting
    case search
    /// The Projects tab's own list (no project open).
    case projects
    case project(ProjectID)
    case label(LabelID)
    case completed
    case trash

    /// The route a row of the Projects tab opens, for the items that are one.
    var projectsRoute: ListRoute? {
        switch self {
        case let .project(id): .project(id)
        case let .label(id): .label(id)
        case .completed: .completed
        case .filters: .filters
        case .reporting: .reporting
        case .assigned: .assigned
        case .trash: .trash
        case .inbox, .today, .upcoming, .search, .projects: nil
        }
    }

    /// The sidebar item for a route that can serve as the root of a tab's stack; `nil`
    /// for a task, and for the project overview, which stays on top of the Projects row.
    init?(projectsRoute route: ListRoute) {
        switch route {
        case let .project(id): self = .project(id)
        case let .label(id): self = .label(id)
        case .completed: self = .completed
        case .filters: self = .filters
        case .reporting: self = .reporting
        case .assigned: self = .assigned
        case .trash: self = .trash
        case .task, .projectOverview: return nil
        }
    }
}

extension NavigationState {
    /// The sidebar row that shows the current list: the selected tab, or for the Projects
    /// tab the project, label, Completed or Assigned to me its path starts with. `nil` on the Projects
    /// tab's own list (no project open), for which the regular-width layout selects its
    /// Projects row.
    public var wideSidebarItem: WideSidebarItem? {
        switch selection {
        case .inbox: return .inbox
        case .today: return .today
        case .upcoming: return .upcoming
        case .search: return .search
        case .projects:
            guard let first = path(for: .projects).first else { return nil }
            return WideSidebarItem(projectsRoute: first)
        }
    }

    /// The state after choosing `item` in the sidebar. A tab keeps its path, as when it
    /// is chosen in the tab bar. A project, label, Completed or Assigned to me becomes the
    /// first route of the Projects tab; what was open on top of it stays only when it was already that
    /// one.
    public func selectingWideSidebarItem(_ item: WideSidebarItem) -> NavigationState {
        var state = self
        switch item {
        case .inbox: state.selection = .inbox
        case .today: state.selection = .today
        case .upcoming: state.selection = .upcoming
        case .search: state.selection = .search
        case .projects:
            state.selection = .projects
            if state.path(for: .projects).first.flatMap(WideSidebarItem.init(projectsRoute:)) != nil {
                state.setPath([], for: .projects)
            }
        case .project, .label, .completed, .assigned, .filters, .reporting, .trash:
            state.selection = .projects
            if let route = item.projectsRoute, state.path(for: .projects).first != route {
                state.setPath([route], for: .projects)
            }
        }
        return state
    }

    /// What the list column pushes on top of the sidebar's list: the selected tab's path,
    /// without the project, label or Completed that the sidebar row already stands for.
    public var wideColumnPath: [ListRoute] {
        let path = path(for: selection)
        guard selection == .projects, let first = path.first, WideSidebarItem(projectsRoute: first) != nil else {
            return path
        }
        return Array(path.dropFirst())
    }

    /// Replaces ``wideColumnPath``, keeping the route the sidebar row stands for.
    public mutating func setWideColumnPath(_ columnPath: [ListRoute]) {
        let path = path(for: selection)
        if selection == .projects, let first = path.first, WideSidebarItem(projectsRoute: first) != nil {
            setPath([first] + columnPath, for: .projects)
        } else {
            setPath(columnPath, for: selection)
        }
    }
}
