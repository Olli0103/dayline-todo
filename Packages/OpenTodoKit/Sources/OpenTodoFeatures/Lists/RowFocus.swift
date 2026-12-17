import Foundation
import Observation
import OpenTodoModel

/// Which row gets the focus back (issue #411): after a task's detail closes, and after a
/// task was deleted, moved or completed from a sheet or a menu, VoiceOver and the keyboard
/// continue on the row the user came from, or on the next one when that row left the list,
/// not at the top of the screen.
///
/// A list keeps one of these and tells it every change of its rows. It remembers, for each
/// row that left, the row that took its place: the one below it, or the one above when it
/// was the last (as ``TaskSelection/neighbour(of:in:)`` chooses the next selection).
public struct RowFocusHistory: Hashable, Sendable {
    /// For a row that left the list: the row that took its place.
    private var successors: [String: String] = [:]

    /// More rows than any list shows at once; beyond it the history starts again.
    private static let limit = 500

    public init() {}

    /// The list showed `old` and now shows `new` (row IDs in display order).
    public mutating func rowsChanged(from old: [String], to new: [String]) {
        guard old != new else { return }
        let shown = Set(new)
        // A row that is back (Undo) needs no stand-in.
        for id in new where successors[id] != nil {
            successors[id] = nil
        }
        for (index, id) in old.enumerated() where !shown.contains(id) {
            let below = old[(index + 1)...].first { shown.contains($0) }
            let above = old[..<index].last { shown.contains($0) }
            successors[id] = below ?? above
        }
        if successors.count > Self.limit {
            successors.removeAll()
        }
    }

    /// The row to focus for `id` among `rows`: `id` itself while the list shows it, else
    /// the row that took its place (and the one that took that row's place, should it have
    /// left as well). `nil` when the list never showed `id` or nothing is left near it.
    public func target(for id: String, in rows: [String]) -> String? {
        let shown = Set(rows)
        var candidate = id
        var visited: Set<String> = []
        while !shown.contains(candidate) {
            guard visited.insert(candidate).inserted, let next = successors[candidate] else { return nil }
            candidate = next
        }
        return candidate
    }
}

/// Asks the list on screen to give the focus back to a row (issue #411). The iPhone shell
/// has one; it asks when a task's detail closes, and the row actions ask after a task was
/// deleted, moved or completed from a sheet or a menu.
///
/// The request names the task the user was on. The list on screen answers with its
/// ``RowFocusHistory``: the row of that task, or the next one when the task left the list.
/// A request stays for a moment (``lifetime``): a task that was just completed or deleted
/// is still a row when the request comes and leaves shortly after, and the list then
/// answers again with the row that took its place. After that moment no list answers, so
/// one that appears later never takes the focus for something long past.
@MainActor
@Observable
public final class RowFocusModel {
    /// One request: a new one for the same task is a different value, so a list sees it
    /// as a change.
    public struct Request: Hashable, Sendable {
        public let serial: Int
        public let taskID: TaskID
        public let createdAt: Date
    }

    /// The latest request; `nil` before the first one and after ``cancel()``.
    public private(set) var request: Request?
    /// How long a request is answered.
    public let lifetime: TimeInterval

    @ObservationIgnored private var serial = 0
    /// The row the latest request was answered with.
    @ObservationIgnored private var answered: String?
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(lifetime: TimeInterval = 3, now: @escaping @MainActor () -> Date = { Date() }) {
        self.lifetime = lifetime
        self.now = now
    }

    /// The focus should return to the row of `taskID`, or to the row that took its place.
    public func restore(_ taskID: TaskID) {
        serial += 1
        answered = nil
        request = Request(serial: serial, taskID: taskID, createdAt: now())
    }

    /// Drops the request: another screen opened and has the focus now.
    public func cancel() {
        answered = nil
        request = nil
    }

    /// The row the list on screen should focus now, given its `history` and its `rows`
    /// (IDs in display order). `nil` when there is no request, it is older than
    /// ``lifetime``, the list has no row for it, or the list already focused that row for
    /// this request.
    public func row(history: RowFocusHistory, rows: [String]) -> String? {
        guard let request else { return nil }
        guard now().timeIntervalSince(request.createdAt) <= lifetime else {
            cancel()
            return nil
        }
        guard let row = history.target(for: request.taskID.rawValue, in: rows), row != answered else { return nil }
        answered = row
        return row
    }
}

extension NavigationState {
    /// The task whose detail was closed between `old` and this state: the selected tab's
    /// path lost the task it ended with and nothing else changed there. `nil` for every
    /// other change, such as another tab, a task opened on top, a project left, or another
    /// workspace, whose lists don't have the task.
    public func closedTask(since old: NavigationState) -> TaskID? {
        guard selection == old.selection, workspace == old.workspace else { return nil }
        let before = old.path(for: selection)
        guard case let .task(id)? = before.last, path(for: selection) == Array(before.dropLast()) else { return nil }
        return id
    }

    /// The task whose detail is open on top of the selected tab, if any.
    public var openTask: TaskID? {
        guard case let .task(id)? = path(for: selection).last else { return nil }
        return id
    }
}

/// Which of the Mac window's commands a key or menu item reaches (issue #422).
///
/// The Task menu's selection commands act on the list's selection whether the list, the
/// sidebar or the inspector has the keyboard focus. Delete (⌘⌫) is the one that a text
/// field needs for itself: with an insertion point in a field it deletes text, as
/// everywhere on the Mac, and it never reaches the selection under a sheet.
public enum SelectionCommandRoute: Hashable, Sendable {
    /// The command acts on the selected tasks.
    case selection
    /// A text field has the insertion point and keeps the key.
    case textField
    /// Nothing happens: a sheet or another window is in front of the list.
    case none

    /// Where Delete goes.
    ///
    /// - Parameters:
    ///   - isEditingText: A text field or text view has the insertion point.
    ///   - isCovered: A sheet, a popover or Quick Add is in front of the list.
    public static func delete(isEditingText: Bool, isCovered: Bool) -> SelectionCommandRoute {
        if isEditingText { return .textField }
        return isCovered ? .none : .selection
    }

    /// Where every other selection command goes (Complete, Priority, When…, Move to
    /// Project…). No text field needs their keys, so only what is in front of the list
    /// counts.
    ///
    /// - Parameter isCovered: A sheet, a popover or another window is in front of the list.
    public static func command(isCovered: Bool) -> SelectionCommandRoute {
        isCovered ? .none : .selection
    }
}

extension SidebarItem {
    /// Whether a task of this list leaves it when it moves to `projectID` (`nil`: no
    /// project): the Inbox loses a task that gets a project, a project one that moves
    /// elsewhere. Today, Upcoming and the other lists show a task whatever its project.
    public func losesTask(movedTo projectID: ProjectID?) -> Bool {
        switch self {
        case .inbox: projectID != nil
        case let .project(id): projectID != id
        case .today, .upcoming, .filters, .reporting, .projects, .completed, .trash, .assigned: false
        }
    }
}
