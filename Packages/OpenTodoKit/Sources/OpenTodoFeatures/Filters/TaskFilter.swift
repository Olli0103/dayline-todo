import Foundation
import OpenTodoModel

/// A built-in filter of the Filters & Labels destination. Each reads only what the window's
/// lists and ``Repository/projectRows(_:)`` already give; none is a server query of its own.
public enum TaskFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// Today's Overdue group: a due date or deadline before today.
    case overdue
    /// Today's tasks that are due today or whose deadline is today. A task Today lists only
    /// because it has started is left out.
    case dueToday = "due-today"
    /// Priority 1 and 2, the two levels a task row tints.
    case highPriority = "high-priority"
    /// Tasks of shared projects that nobody is assigned to.
    case unassigned

    public var id: String { rawValue }

    /// The lowest priority level that still counts as high (1 is the highest).
    public static let lowestHighPriority = 2

    /// `true` when `task` has a priority ``highPriority`` lists.
    public static func isHighPriority(_ task: TaskItem) -> Bool {
        task.priority <= lowestHighPriority
    }

    /// `true` when `task`, one of Today's tasks that is not overdue, is there for its due
    /// date or deadline and not only because it has started.
    static func isDue(_ task: TaskItem, on today: CalendarDay) -> Bool {
        if task.due != nil { return true }
        return task.deadline.map { $0 <= today } ?? false
    }
}

/// What the Filters & Labels destination has open.
public enum FiltersDestination: Hashable, Sendable {
    case filter(TaskFilter)
    case label(LabelID)
}

/// The search field of the Filters & Labels destination: every word of the query has to be
/// in the text, ignoring case and diacritics. It runs over what the screen already shows.
public enum FiltersSearch {
    public static func matches(_ text: String, query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// `true` for a query without words, which filters nothing.
    public static func isBlank(_ query: String) -> Bool {
        query.allSatisfy(\.isWhitespace)
    }

    /// `tasks` whose title matches, in the order given. An encrypted title never matches:
    /// its stored value is not what the row shows.
    public static func tasks(_ tasks: [TaskItem], matching query: String) -> [TaskItem] {
        guard !isBlank(query) else { return tasks }
        return tasks.filter { !$0.isTitleEncrypted && matches($0.title, query: query) }
    }

    /// `labels` whose name matches, in the order given. An encrypted name never matches: its
    /// stored value is not what the row shows (issue #32).
    public static func labels(_ labels: [TaskLabel], matching query: String) -> [TaskLabel] {
        guard !isBlank(query) else { return labels }
        return labels.filter { !EncryptedValue.isEncrypted($0.name) && matches($0.name, query: query) }
    }
}
