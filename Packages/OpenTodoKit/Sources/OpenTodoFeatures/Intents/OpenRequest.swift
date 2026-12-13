import Foundation
import OpenTodoModel

/// A place in the app that something outside it asks to show: Open Today and Open Inbox
/// (Siri, Shortcuts), or a task picked in Spotlight (WP-50).
public enum OpenRequest: Hashable, Sendable {
    case today
    case inbox
    case task(TaskID)
}

/// Requests to open a place, waiting for a window to take them. Only the latest counts,
/// and only one window takes it (``take()``).
public struct PendingOpenRequests: Hashable, Sendable {
    /// Increases with every request; windows observe it.
    public private(set) var count = 0
    private var pending: OpenRequest?

    public init() {}

    public mutating func request(_ request: OpenRequest) {
        pending = request
        count += 1
    }

    /// The request waiting, if any; it is gone afterwards.
    public mutating func take() -> OpenRequest? {
        defer { pending = nil }
        return pending
    }
}

extension NavigationState {
    /// The iPhone's navigation after `request`: Today or the Inbox at the top of its tab;
    /// a task's detail pushed onto the selected tab (Search's results stay behind it), once.
    public func opening(_ request: OpenRequest) -> NavigationState {
        var state = self
        switch request {
        case .today:
            state.selection = .today
            state.setPath([], for: .today)
        case .inbox:
            state.selection = .inbox
            state.setPath([], for: .inbox)
        case let .task(id):
            let path = state.path(for: state.selection)
            if path.last != .task(id) {
                state.setPath(path + [.task(id)], for: state.selection)
            }
        }
        return state
    }
}

extension SidebarItem {
    /// The Mac sidebar list that shows `task`: its project; else the Inbox; else Today
    /// when Today lists it (due, deadline or start today or earlier); else Upcoming.
    public static func home(of task: TaskItem, now: Date, calendar: Calendar) -> SidebarItem {
        if let projectID = task.projectID { return .project(projectID) }
        if task.isInInbox { return .inbox }
        if TodayBucketing.todayGroup(for: task, now: now, calendar: calendar) != nil { return .today }
        return .upcoming
    }
}
