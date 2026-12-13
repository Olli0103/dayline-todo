import Foundation

/// Which completed tasks a Completed list shows (issue #89): every project's and the
/// Inbox's, or one project's own (not its sub-projects', like the project's open list).
public enum CompletedScope: Hashable, Sendable {
    /// Every completed task.
    case all
    /// The completed tasks of one project (its own, not its sub-projects').
    case project(ProjectID)
}

/// One day of the Completed list: the tasks completed on that day of the account (its
/// calendar day from the day start on, ``DayStart``), most recently completed first.
public struct CompletedDay: Identifiable, Hashable, Sendable {
    public var day: CalendarDay
    public var tasks: [TaskItem]

    public init(day: CalendarDay, tasks: [TaskItem]) {
        self.day = day
        self.tasks = tasks
    }

    public var id: CalendarDay { day }
}

/// The Completed list rule (issue #89, docs/ux-concept.md §6.3, owner decision Q8):
/// every completed task of the local copy, most recently completed first, never deleted
/// ones. Same order as ``CompletedToday`` (which is this list cut to the account's day).
///
/// The stores add the list rule that tasks of a deleted project are hidden, which a
/// task alone cannot tell.
///
/// A completed repeating series is listed like any other completed task; whether the
/// circle can reopen it is ``TaskItem/canChangeCompletion`` (docs/architecture.md,
/// "Writes this client refuses").
///
/// A **skipped** occurrence record (`completed_at` and `skipped` set) is not a completion
/// and is never listed or counted (``isCompletion(_:)``; owner decision 2026-12-10, issue
/// #83). This follows upstream v1.15.0: "A skipped record is not a completion: it is not
/// listed in Completed, does not match `completed` filters" (docs/recurrence.md
/// L140-L141), and "A skipped occurrence is not shown anywhere apart from a habit's grid"
/// (L528-L529). Nothing is deleted; once reopened elsewhere (`completed_at: null`) the
/// record is an open occurrence again, whatever `skipped` still holds.
public enum CompletedList {
    /// `true` when `task` counts as completed: it has a completion time, is not deleted
    /// and is not a skipped occurrence record. The rule of this list and of
    /// ``CompletedToday``.
    public static func isCompletion(_ task: TaskItem) -> Bool {
        !task.isDeleted && task.completedAt != nil && !task.serverFacts.isSkipped
    }

    /// `true` when `task` is completed (``isCompletion(_:)``) and in `scope`.
    public static func contains(_ task: TaskItem, in scope: CompletedScope) -> Bool {
        guard isCompletion(task) else { return false }
        switch scope {
        case .all: return true
        case let .project(id): return task.projectID == id
        }
    }

    /// The tasks of `tasks` in `scope`, most recently completed first, equal times by ID.
    public static func tasks(_ tasks: some Sequence<TaskItem>, in scope: CompletedScope) -> [TaskItem] {
        tasks.filter { contains($0, in: scope) }.sorted(by: CompletedToday.isOrderedBefore)
    }

    /// How many tasks a Completed list shows at first, and how many more each "Show More"
    /// adds (issue #168): the screen decodes only these, not the whole history, on every
    /// change.
    public static let pageSize = 50

    /// The first `limit` tasks of ``tasks(_:in:)`` and how many there are in all (issue
    /// #168): one page of the list. A `limit` below 0 counts as 0.
    public static func page(
        _ tasks: some Sequence<TaskItem>, in scope: CompletedScope, limit: Int
    ) -> CompletedPage {
        let all = self.tasks(tasks, in: scope)
        return CompletedPage(tasks: Array(all.prefix(max(limit, 0))), totalCount: all.count)
    }

    /// `tasks` (completed, in list order) grouped by the account's day of their completion
    /// time in `calendar` (``DayStart/day(of:in:)``; with 04:30, a task completed at 01:00
    /// belongs to the day before, as in Today and completed today), newest day first. The
    /// order inside a day is kept. Tasks without a completion time are left out.
    public static func days(_ tasks: [TaskItem], calendar: Calendar, dayStartMinutes: Int = 0) -> [CompletedDay] {
        let dayStart = DayStart(minutes: dayStartMinutes)
        var result: [CompletedDay] = []
        var index: [CalendarDay: Int] = [:]
        for task in tasks {
            guard let completedAt = task.completedAt else { continue }
            let day = dayStart.day(of: completedAt, in: calendar)
            if let position = index[day] {
                result[position].tasks.append(task)
            } else {
                index[day] = result.count
                result.append(CompletedDay(day: day, tasks: [task]))
            }
        }
        // Already newest first when `tasks` is; sorting keeps it right for any input.
        return result.sorted { $0.day > $1.day }
    }
}

/// One page of the Completed list (issue #168): the most recently completed tasks of a
/// scope, at most as many as asked for, and how many the scope holds in all. The screen
/// asks for more with "Show More" instead of decoding the whole history on every change.
public struct CompletedPage: Hashable, Sendable {
    /// At most the requested number of tasks, most recently completed first.
    public var tasks: [TaskItem]
    /// Every completed task of the scope, those not in ``tasks`` included.
    public var totalCount: Int

    public init(tasks: [TaskItem] = [], totalCount: Int? = nil) {
        self.tasks = tasks
        self.totalCount = max(totalCount ?? tasks.count, tasks.count)
    }

    /// `true` when the scope holds more completed tasks than ``tasks``.
    public var hasMore: Bool { totalCount > tasks.count }
}
