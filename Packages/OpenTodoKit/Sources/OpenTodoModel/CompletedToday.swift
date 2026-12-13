import Foundation

/// The "completed today" rule (issue #75): tasks completed since the start of the
/// account's day, for the Watch snapshot, so completions made on the iPhone or the Mac
/// stay visible there.
///
/// "Today" is the account's day of `now` in the given calendar and time zone (the
/// device's): from its start up to, not including, the start of the next day. The day
/// starts at the account's day start (`user_prefs.day_start`, `dayStartMinutes` after
/// midnight; 0 is midnight), by the rule the Repository's Today list applies (issue
/// #139, ``DayStart``): an instant before the day start on the wall clock belongs to the
/// previous day. With 04:30, a task completed at 22:00 on Wednesday still counts at 02:00 on
/// Thursday, and no longer at 05:00. Deleted tasks and skipped occurrence records never
/// count (``CompletedList/isCompletion(_:)``, issue #83). Order: most recently completed
/// first, then by ID.
///
/// The stores add the list rule that tasks of a deleted project are hidden, which a
/// task alone cannot tell.
public enum CompletedToday {
    /// The account's day of `now`: its start up to the start of the next day, each the
    /// calendar day at the day start on the wall clock (``DayStart/interval(containing:in:)``).
    public static func interval(now: Date, calendar: Calendar, dayStartMinutes: Int = 0) -> Range<Date> {
        DayStart(minutes: dayStartMinutes).interval(containing: now, in: calendar)
    }

    /// `true` when `task` counts as completed (``CompletedList/isCompletion(_:)``) and was
    /// completed within ``interval(now:calendar:dayStartMinutes:)``.
    public static func contains(_ task: TaskItem, now: Date, calendar: Calendar, dayStartMinutes: Int = 0) -> Bool {
        guard CompletedList.isCompletion(task), let completedAt = task.completedAt else { return false }
        return interval(now: now, calendar: calendar, dayStartMinutes: dayStartMinutes).contains(completedAt)
    }

    /// The tasks of `tasks` completed today, most recently completed first.
    public static func tasks(
        _ tasks: some Sequence<TaskItem>, now: Date, calendar: Calendar, dayStartMinutes: Int = 0
    ) -> [TaskItem] {
        let day = interval(now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
        return tasks.filter { task in
            guard CompletedList.isCompletion(task), let completedAt = task.completedAt else { return false }
            return day.contains(completedAt)
        }.sorted(by: isOrderedBefore)
    }

    /// Most recently completed first; equal times by ID.
    public static func isOrderedBefore(_ a: TaskItem, _ b: TaskItem) -> Bool {
        let first = a.completedAt ?? .distantPast
        let second = b.completedAt ?? .distantPast
        if first != second { return first > second }
        return a.id < b.id
    }
}
