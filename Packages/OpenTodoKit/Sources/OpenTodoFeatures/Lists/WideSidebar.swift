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
    /// without the project, label or Completed that the sidebar row already stands for, and
    /// without the open task, which stands beside the list in the inspector (``openTask``).
    public var wideColumnPath: [ListRoute] {
        wideParts.column
    }

    /// Replaces ``wideColumnPath``, keeping the route the sidebar row stands for. The open
    /// task stays while the column shows the same list (a navigation stack also writes its
    /// path back unchanged), and closes when the column moves to another one. A task at the
    /// end of `columnPath` becomes the open task.
    public mutating func setWideColumnPath(_ columnPath: [ListRoute]) {
        let parts = wideParts
        guard columnPath != parts.column else { return }
        setPath(parts.root + columnPath, for: selection)
    }

    /// Shows `task` in the inspector beside the list, in place of the one that is open, or
    /// closes the inspector with `nil`. On the same path the compact layout pushes the task
    /// over its list, so a window that becomes narrow keeps it open.
    public mutating func inspectWideTask(_ task: TaskID?) {
        let parts = wideParts
        setPath(parts.root + parts.column + (task.map { [.task($0)] } ?? []), for: selection)
    }

    /// The selected tab's path in two parts: the route the sidebar row stands for, and the
    /// lists pushed on top of it. Tasks are in neither.
    private var wideParts: (root: [ListRoute], column: [ListRoute]) {
        let lists = path(for: selection).filter { route in
            if case .task = route { false } else { true }
        }
        guard selection == .projects, let first = lists.first, WideSidebarItem(projectsRoute: first) != nil else {
            return ([], lists)
        }
        return ([first], Array(lists.dropFirst()))
    }
}

/// Whether the regular-width layout shows its sidebar.
///
/// The user's choice is kept (``prefersSidebar``, in scene storage). A window that is too
/// narrow for the sidebar, the list and a task beside each other puts the sidebar away while
/// the task is open and brings it back afterwards, so neither the list nor the task is
/// squeezed or covered. Showing the sidebar there anyway closes the task.
public struct WideSidebarVisibility: Hashable, Sendable {
    /// The list column's least width beside an open task.
    public static let minimumListWidth: Double = 360
    /// The inspector's width at the usual text size.
    public static let usualInspectorWidth: Double = 340

    /// What the user chose with the sidebar button or its command.
    public private(set) var prefersSidebar: Bool
    /// The window's width; `nil` before the first layout.
    private var width: Double?
    private var sidebarWidth: Double = 0
    /// The inspector's usual width scaled with the text size.
    private var scaledInspectorWidth = Self.usualInspectorWidth
    private var hasInspector = false

    public init(prefersSidebar: Bool = true) {
        self.prefersSidebar = prefersSidebar
    }

    /// The sidebar is on screen.
    public var isShown: Bool { prefersSidebar && !isCrowded }

    /// Whether ``isShown`` is known: with a task open it waits for the window's width. The
    /// split view takes the columns it starts with for the user's and reports them back
    /// once it has laid out, so it must not start with a guess.
    public var isDecided: Bool { !hasInspector || width != nil }

    /// An open task leaves no room for the sidebar.
    private var isCrowded: Bool {
        guard hasInspector, let width else { return false }
        return width < sidebarWidth + Self.minimumListWidth + inspectorWidth
    }

    /// The inspector's width: its usual width grown with the text size (audit E-6), at most
    /// half the window and never so wide that the list is left less than its least width. It
    /// is never narrower than usual.
    public var inspectorWidth: Double {
        let preferred = max(scaledInspectorWidth, Self.usualInspectorWidth)
        guard let width else { return Self.usualInspectorWidth }
        return min(preferred, max(Self.usualInspectorWidth, min(width / 2, width - Self.minimumListWidth)))
    }

    /// - Parameters:
    ///   - width: The window's new width; `nil` when only the text size changed.
    ///   - inspectorWidth: The inspector's usual width scaled with the text size; `nil`
    ///     keeps the last one.
    public mutating func layoutChanged(width: Double? = nil, sidebarWidth: Double, inspectorWidth: Double? = nil) {
        if let width { self.width = width }
        self.sidebarWidth = sidebarWidth
        if let inspectorWidth { scaledInspectorWidth = inspectorWidth }
    }

    public mutating func inspectorChanged(isShown: Bool) {
        hasInspector = isShown
    }

    /// The user showed or hid the sidebar.
    /// - Returns: `true` when the open task has to close to make room for it.
    public mutating func userChanged(to shown: Bool) -> Bool {
        guard shown != isShown else { return false }
        prefersSidebar = shown
        return shown && isCrowded
    }
}
