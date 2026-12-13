import Foundation

/// Where a due date falls relative to "today".
public enum DueBucket: String, Hashable, Sendable, Codable {
    /// Due on a day before today.
    case overdue
    /// Due today (any time today, including a time that has already passed).
    case today
    /// Due on a day after today.
    case upcoming
}

/// The group of the Today view an open task is listed in
/// (``TodayBucketing/todayGroup(for:now:calendar:)``).
public enum TodayGroup: String, Hashable, Sendable, Codable, CaseIterable {
    /// **Earlier** upstream, shown as Overdue: planned for an earlier day, or a deadline
    /// that has passed while the task is not planned for today.
    case overdue
    /// Among the day's tasks.
    case today
    /// **This Evening**, below the day's tasks.
    case evening
}

/// The contents of the Today destination: Overdue (upstream "Earlier") at the top, the
/// day's tasks, then This Evening (docs/design.md; server-contract.md §6).
public struct TodayBuckets: Hashable, Sendable, Codable {
    /// Open tasks planned for an earlier day, or whose deadline has passed and that are
    /// not planned for today; oldest first.
    public var overdue: [TaskItem]
    /// The day's tasks: due today, deadline today, or started (all-day first, then timed
    /// by time, then the tasks without a due date today), except This Evening's.
    public var today: [TaskItem]
    /// This Evening: the day's tasks with ``TaskItem/evening`` set, in the same order.
    public var evening: [TaskItem]

    public init(overdue: [TaskItem] = [], today: [TaskItem] = [], evening: [TaskItem] = []) {
        self.overdue = overdue
        self.today = today
        self.evening = evening
    }

    /// Every task of the Today view, in display order: Overdue, the day, This Evening.
    public var all: [TaskItem] { overdue + today + evening }

    public var isEmpty: Bool { overdue.isEmpty && today.isEmpty && evening.isEmpty }
    public var count: Int { overdue.count + today.count + evening.count }

    private enum CodingKeys: String, CodingKey {
        case overdue, today, evening
    }

    /// Decodes; a value written before This Evening existed has no `evening` key.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            overdue: try container.decode([TaskItem].self, forKey: .overdue),
            today: try container.decode([TaskItem].self, forKey: .today),
            evening: try container.decodeIfPresent([TaskItem].self, forKey: .evening) ?? []
        )
    }
}

/// Pure Today/Overdue bucketing. `now` and `calendar` are always injected; nothing
/// here reads the system clock or the current time zone.
///
/// Rules from docs/server-contract.md ("Today bucketing"):
/// - Buckets compare **calendar days in the viewer's zone** (`calendar`); the time of
///   day is ignored. A timed task due earlier today stays in Today.
/// - All-day and floating timed dues use their stored date as it is, in every zone.
/// - A zoned due is first converted to the viewer's zone, then bucketed and sorted by
///   the converted date and time.
/// - Completed and deleted tasks never appear.
///
/// Planning fields (WP-27b; upstream docs/today-and-upcoming.md and
/// docs/deadlines-and-start-dates.md, v1.15.0), see ``todayGroup(for:now:calendar:)``:
/// - Deadline: "a task whose deadline is today shows up even if it has no due date or is
///   planned for later. If the deadline has already passed and the task isn't planned
///   for today, it sits under **Earlier**." A deadline is a floating date.
/// - Start: "A task whose start date has come shows up in Today too, with a **Started**
///   chip, and stays until you complete it, give it a date or defer it again. Deferred
///   and parked tasks stay out of Today, unless their due date or deadline has come: a
///   hard date always wins."
/// - This Evening: "**This Evening** tasks get their own group below the day's tasks";
///   `evening` "the task is grouped below the day's tasks in Today" (docs/api.md). A task
///   in Earlier stays in Earlier.
///
/// Today and Upcoming are separate views, not one partition: a task due later whose
/// deadline is today (or has passed) is in Today and also listed on its due day in
/// Upcoming ("A task with both dates is listed under its due date only"), as upstream.
///
/// `user_prefs.day_start` is applied by the caller: these rules only ask which calendar day
/// `now` falls on, and `LiveRepository` passes `now` moved back by the day start (WP-24).
/// Day parts and time sectors (WP-27c):
/// - Grouping by Morning and Afternoon is ``TodayBuckets/groupedByDayPart(calendar:)``,
///   only for an account with day parts on; these buckets stay as they are either way.
/// - A time sector never brings a task into Today and never makes it overdue: "A task
///   with a sector and no do-on date is planned. It … is never overdue, and is in Today
///   only when its deadline is" (docs/time-sectors.md v1.15.0). The rules below already
///   say exactly that, because they read only the due date, the deadline and the start;
///   upstream's own Today selection does not read the sector either (web/src/lib/views.ts
///   v1.15.0, `inToday`, `overdueInToday`), so a passed deadline still puts a sectored
///   task in Earlier, like any other passed deadline.
///
/// Not modelled yet (the server has them; later work packages add them): Blocked, and
/// assignment.
public enum TodayBucketing {
    /// The bucket for a due date.
    public static func bucket(for due: Due, now: Date, calendar: Calendar) -> DueBucket {
        let today = CalendarDay(now, in: calendar)
        let day = due.local(in: calendar).date
        if day < today { return .overdue }
        if day == today { return .today }
        return .upcoming
    }

    /// The bucket of a task: ``DueBucket/overdue`` and ``DueBucket/today`` for the Today
    /// view (This Evening counts as today, see ``todayGroup(for:now:calendar:)``), else
    /// ``DueBucket/upcoming`` when Upcoming lists it
    /// (``upcomingDay(for:now:calendar:)``), else `nil`.
    public static func bucket(for task: TaskItem, now: Date, calendar: Calendar) -> DueBucket? {
        switch todayGroup(for: task, now: now, calendar: calendar) {
        case .overdue?: return .overdue
        case .today?, .evening?: return .today
        case nil: return upcomingDay(for: task, now: now, calendar: calendar) == nil ? nil : .upcoming
        }
    }

    /// The Today group of an open task, or `nil` when Today does not list it (completed,
    /// deleted, no hard date that has come and not started, parked, or deferred).
    ///
    /// In this order (upstream v1.15.0, quoted in the type's documentation):
    /// 1. A due date before today → ``TodayGroup/overdue``.
    /// 2. A deadline before today, not due today → ``TodayGroup/overdue``.
    /// 3. Due today, or the deadline is today → the day (``TodayGroup/today``, or
    ///    ``TodayGroup/evening`` with ``TaskItem/evening``).
    ///
    ///    Rules 1–3 apply to deferred and parked tasks too: "a hard date always wins".
    /// 4. Parked (Someday) or deferred (start date after today) → `nil`: "Deferred and
    ///    parked tasks stay out of Today".
    /// 5. Started (start date today or earlier) and no due date → the day (or This
    ///    Evening): it "stays until you complete it, give it a date or defer it again".
    public static func todayGroup(for task: TaskItem, now: Date, calendar: Calendar) -> TodayGroup? {
        guard !task.isCompleted, !task.isDeleted else { return nil }
        let today = CalendarDay(now, in: calendar)
        let dueDay = task.due?.local(in: calendar).date
        let day: TodayGroup = task.evening ? .evening : .today
        if let dueDay, dueDay < today { return .overdue }
        if let deadline = task.deadline, deadline < today, dueDay != today { return .overdue }
        if dueDay == today || task.deadline == today { return day }
        if task.isSomeday || task.isDeferred(today: today) { return nil }
        if task.hasStarted(today: today), task.due == nil { return day }
        return nil
    }

    /// The day Upcoming lists an open task on (in the viewer's zone), or `nil` when it does
    /// not list it.
    ///
    /// Upstream docs/today-and-upcoming.md v1.15.0, "Plan your week with Upcoming":
    /// 1. Parked (Someday) → `nil`; deferred (start date after today) → its start day if it
    ///    has no project and no due date, else `nil`: "Deferred and parked tasks are left
    ///    out until they start, except one without a project or due date, listed under its
    ///    start day."
    /// 2. Due after today → the due day: "Upcoming lists everything that has a date after
    ///    today"; "A task with both dates is listed under its due date only".
    /// 3. No due date and a deadline after today → the deadline day: "A task with a
    ///    deadline but no due date is listed under its deadline day, after the tasks due
    ///    that day."
    public static func upcomingDay(for task: TaskItem, now: Date, calendar: Calendar) -> CalendarDay? {
        guard !task.isCompleted, !task.isDeleted else { return nil }
        let today = CalendarDay(now, in: calendar)
        if task.isSomeday { return nil }
        if let start = task.start?.day, start > today {
            return task.projectID == nil && task.due == nil ? start : nil
        }
        if let due = task.due {
            let dueDay = due.local(in: calendar).date
            return dueDay > today ? dueDay : nil
        }
        if let deadline = task.deadline, deadline > today { return deadline }
        return nil
    }

    /// Splits `tasks` into Overdue, the day and This Evening.
    /// - Overdue: by the day the task became overdue (its due date, else its deadline),
    ///   then by time, then `(position, id)`.
    /// - The day and This Evening: by local date and time (all-day before timed), then
    ///   `(position, id)`; tasks without a due date today (deadline today, started) after
    ///   the dated ones.
    public static func buckets(
        for tasks: some Sequence<TaskItem>,
        now: Date,
        calendar: Calendar
    ) -> TodayBuckets {
        var overdue: [TaskItem] = []
        var today: [TaskItem] = []
        var evening: [TaskItem] = []
        for task in tasks {
            switch todayGroup(for: task, now: now, calendar: calendar) {
            case .overdue: overdue.append(task)
            case .today: today.append(task)
            case .evening: evening.append(task)
            case nil: break
            }
        }
        let todayDay = CalendarDay(now, in: calendar)
        return TodayBuckets(
            overdue: sortedByOverdueDay(overdue, today: todayDay, calendar: calendar),
            today: sortedByDue(today, calendar: calendar),
            evening: sortedByDue(evening, calendar: calendar)
        )
    }

    /// How many calendar days `due` lies before today (0 when due today or later).
    /// Used for text such as "Overdue since yesterday".
    public static func daysOverdue(_ due: Due, now: Date, calendar: Calendar) -> Int {
        let today = CalendarDay(now, in: calendar)
        return max(0, due.local(in: calendar).date.days(until: today))
    }

    /// How many calendar days `deadline` lies before today (0 when it is today or later).
    /// Used for text such as "Deadline 2 days ago".
    public static func daysPastDeadline(_ deadline: CalendarDay, now: Date, calendar: Calendar) -> Int {
        max(0, deadline.days(until: CalendarDay(now, in: calendar)))
    }

    /// Sorted by local date and time (all-day before timed on the same day), then by
    /// `(position, id)`; tasks without a due date last. Shared with ``UpcomingGrouping``.
    static func sortedByDue(_ tasks: [TaskItem], calendar: Calendar) -> [TaskItem] {
        let keyed = tasks.map { task -> (key: SortKey, task: TaskItem) in
            let local = task.due?.local(in: calendar)
            return (SortKey(date: local?.date, time: local?.time, position: task.position, id: task.id), task)
        }
        return keyed.sorted { $0.key < $1.key }.map(\.task)
    }

    /// Overdue order: the due date when it is before `today`, else the passed deadline
    /// (with no time), then as ``sortedByDue(_:calendar:)``.
    private static func sortedByOverdueDay(_ tasks: [TaskItem], today: CalendarDay, calendar: Calendar)
        -> [TaskItem]
    {
        let keyed = tasks.map { task -> (key: SortKey, task: TaskItem) in
            let local = task.due?.local(in: calendar)
            if let local, local.date < today {
                return (SortKey(date: local.date, time: local.time, position: task.position, id: task.id), task)
            }
            return (SortKey(date: task.deadline, time: nil, position: task.position, id: task.id), task)
        }
        return keyed.sorted { $0.key < $1.key }.map(\.task)
    }

    private struct SortKey: Comparable {
        var date: CalendarDay?
        var time: WallTime?
        var position: Double
        var id: TaskID

        static func < (a: SortKey, b: SortKey) -> Bool {
            if a.date != b.date {
                guard let x = a.date else { return false }
                guard let y = b.date else { return true }
                return x < y
            }
            if a.time != b.time {
                // All-day (no time) first.
                guard let y = b.time else { return false }
                guard let x = a.time else { return true }
                return x < y
            }
            return (a.position, a.id) < (b.position, b.id)
        }
    }
}
