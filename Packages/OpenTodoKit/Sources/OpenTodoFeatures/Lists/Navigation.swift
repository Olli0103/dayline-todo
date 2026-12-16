import Foundation
import OpenTodoModel

/// The top-level destinations of the app (docs/design.md, "Information architecture"),
/// in tab order: Inbox · Today · Upcoming · Projects · Search. The iPhone shows them as
/// tabs and opens on Today; the Mac shows the lists in the sidebar and Search in the
/// toolbar.
public enum Destination: String, Hashable, Sendable, Codable, CaseIterable {
    case inbox
    case today
    case upcoming
    case projects
    case search
}

/// A screen pushed onto a destination's navigation stack.
public enum ListRoute: Hashable, Sendable, Codable {
    /// The open tasks of one project.
    case project(ProjectID)
    /// The detail of one task.
    case task(TaskID)
    /// The open tasks carrying one label (Projects tab, WP-29).
    case label(LabelID)
    /// Every completed task, newest first, by day (Projects tab, issue #89).
    case completed
    case trash
    /// Every project with its progress, to find and manage them (Projects tab).
    case projectOverview
    /// The open tasks assigned to the user (Projects tab, issue #159).
    case assigned
    case filters
    case reporting
}

/// Identifies one scrollable list, for remembering its scroll position.
public enum ListKey: Hashable, Sendable {
    case today
    case inbox
    case upcoming
    case projects
    case project(ProjectID)
    /// The open tasks of one label (Projects tab, ``ListRoute/label(_:)``).
    case label(LabelID)
    case search
    /// The Completed list (``ListRoute/completed``).
    case completed
    case trash
    /// Assigned to me (``ListRoute/assigned``).
    case assigned
    case filters
    case reporting

    /// A stable string, used as the key in ``NavigationState/scrollAnchors``.
    public var rawValue: String {
        switch self {
        case .today: "today"
        case .inbox: "inbox"
        case .upcoming: "upcoming"
        case .projects: "projects"
        case let .project(id): "project:\(id.rawValue)"
        case let .label(id): "label:\(id.rawValue)"
        case .search: "search"
        case .completed: "completed"
        case .trash: "trash"
        case .filters: "filters"
        case .reporting: "reporting"
        case .assigned: "assigned"
        }
    }
}

/// Everything needed to put the navigation back the way the user left it: the
/// selected destination, each destination's navigation path, the search text and the
/// scroll position of each list.
///
/// It is plain data so the iPhone shell can keep it in scene storage (restored across
/// launches) and the Mac shell can reuse the same routes. A route that points to a
/// project or task that no longer exists is kept; its screen shows "not available".
public struct NavigationState: Hashable, Sendable, Codable {
    /// The selected destination (tab).
    public var selection: Destination
    /// Each destination's navigation path, root first. Missing means empty.
    public var paths: [Destination: [ListRoute]]
    /// The text in the search field.
    public var searchQuery: String
    /// The first visible row of each list, by ``ListKey/rawValue``: a task or project ID.
    public var scrollAnchors: [String: String]
    /// The workspace the projects, tasks and labels in ``paths`` were opened in; `nil`
    /// before it is known and on a server without workspaces. ``entering(_:keeping:)``
    /// sets it. Optional, so state stored without it still decodes.
    public internal(set) var workspace: WorkspaceID?

    public init(
        selection: Destination = .today,
        paths: [Destination: [ListRoute]] = [:],
        searchQuery: String = "",
        scrollAnchors: [String: String] = [:]
    ) {
        self.selection = selection
        self.paths = paths
        self.searchQuery = searchQuery
        self.scrollAnchors = scrollAnchors
    }

    /// The navigation path of `destination`.
    public func path(for destination: Destination) -> [ListRoute] {
        paths[destination] ?? []
    }

    /// Replaces the navigation path of `destination`.
    public mutating func setPath(_ path: [ListRoute], for destination: Destination) {
        paths[destination] = path.isEmpty ? nil : path
    }

    /// The remembered first visible row of `list`.
    public func scrollAnchor(for list: ListKey) -> String? {
        scrollAnchors[list.rawValue]
    }

    /// Remembers (or, with `nil`, forgets) the first visible row of `list`.
    public mutating func setScrollAnchor(_ anchor: String?, for list: ListKey) {
        scrollAnchors[list.rawValue] = anchor
    }

    /// The state as data, without an owner. The app stores ``encoded(for:)`` (issue #54).
    public func encoded() -> Data? {
        try? JSONEncoder().encode(Stored(version: Self.version, state: self))
    }

    /// The state stored by ``encoded()``, or the default state for missing, damaged or
    /// outdated data (navigation is a convenience; it never blocks launch).
    public static func decoded(from data: Data?) -> NavigationState {
        guard let data,
            let stored = try? JSONDecoder().decode(Stored.self, from: data),
            stored.version == version
        else { return NavigationState() }
        return stored.state
    }

    /// Bumped whenever the stored shape or meaning changes, so older state is dropped
    /// instead of half-restored. 2: the Upcoming tab and the new tab order (WP-18).
    private static let version = 2

    private struct Stored: Codable {
        var version: Int
        var state: NavigationState
    }
}
