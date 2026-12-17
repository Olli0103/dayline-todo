import Foundation

/// One day of the Upcoming destination: the open tasks listed on that calendar day in the
/// viewer's zone (docs/design.md, "Information architecture").
public struct UpcomingDay: Identifiable, Hashable, Sendable, Codable {
    /// The calendar day in the viewer's zone (a zoned due is converted first).
    public var day: CalendarDay
    /// Open tasks listed that day: those due that day first (all-day, then timed by local
    /// time, then `(position, id)`), then the tasks listed by their deadline or start day,
    /// by `(position, id)`. Never empty.
    public var tasks: [TaskItem]

    public init(day: CalendarDay, tasks: [TaskItem]) {
        self.day = day
        self.tasks = tasks
    }

    public var id: CalendarDay { day }
}

/// Pure Upcoming grouping. `now` and `calendar` are always injected; nothing here
/// reads the system clock or the current time zone.
///
/// Rules (docs/server-contract.md, "Today bucketing", last item; upstream
/// docs/today-and-upcoming.md v1.15.0, "Plan your week with Upcoming"):
/// - "Upcoming lists everything that has a date after today", grouped by calendar day in
///   the viewer's zone (``TodayBucketing/upcomingDay(for:now:calendar:)``). All-day and
///   floating dues use their stored date, a zoned due is converted to the viewer's zone
///   first, the time of day is ignored. A task can also be in Today (a deadline today or
///   passed while it is due later).
/// - "A task with a deadline but no due date is listed under its deadline day, after the
///   tasks due that day. A task with both dates is listed under its due date only."
/// - "Deferred and parked tasks are left out until they start, except one without a
///   project or due date, listed under its start day."
/// - Days are in ascending order; there is no horizon (every future day that has a
///   task is listed). Days without tasks are not listed.
/// - Completed and deleted tasks never appear.
///
/// `user_prefs.day_start` is applied by the caller, as for ``TodayBucketing``: `LiveRepository`
/// passes `now` moved back by the day start (WP-24).
public enum UpcomingGrouping {
    /// The Upcoming days for `tasks`, earliest first.
    public static func days(
        for tasks: some Sequence<TaskItem>,
        now: Date,
        calendar: Calendar
    ) -> [UpcomingDay] {
        var byDay: [CalendarDay: [TaskItem]] = [:]
        for task in tasks {
            guard let day = TodayBucketing.upcomingDay(for: task, now: now, calendar: calendar) else { continue }
            byDay[day, default: []].append(task)
        }
        return byDay.keys.sorted().map { day in
            UpcomingDay(day: day, tasks: TodayBucketing.sortedByDue(byDay[day] ?? [], calendar: calendar))
        }
    }
}

/// Open-task counts for badges and the project list.
///
/// Every count uses exactly the rules of the list it stands for, so a badge always
/// matches what the list shows: completed and deleted tasks never count, subtasks count
/// like any other task.
///
/// Planning fields (WP-27b): the Inbox count follows ``TaskItem/isInInbox`` (a start date
/// or Someday takes a task out, a deadline alone does not), and Today and Overdue follow
/// ``TodayBucketing/todayGroup(for:now:calendar:)`` (a deadline today counts for Today, a
/// passed deadline for Overdue, This Evening for Today, deferred and parked tasks only
/// once a hard date has come). A project counts every open task its own screen lists
/// (`Repository.project(_:)`), deferred and Someday ones included (owner decision
/// 2026-12-08, issue #152). This differs from upstream docs/sidebar-counts-and-order.md
/// v1.15.0 ("A project counts its open tasks except deferred and Someday ones") on
/// purpose: the row count and the project screen must agree.
///
/// Time sectors (WP-27c): the Inbox count follows ``TaskItem/isInInbox``, so a sector takes
/// a task out of it. A sector changes no other count: upstream counts a project's "open
/// tasks except deferred and Someday ones" and does not read the sector there
/// (web/src/lib/views.ts v1.15.0, `openCount`).
public struct OpenTaskCounts: Hashable, Sendable, Codable {
    /// Open tasks in the Inbox (``TaskItem/isInInbox``).
    public var inbox: Int
    /// Open tasks the Today view lists: the day, This Evening **plus overdue**
    /// (``TodayBuckets/count``).
    public var today: Int
    /// The overdue part of ``today`` (``TodayBuckets/overdue``).
    public var overdue: Int
    /// Open tasks per project: every task the project's own list shows, deferred (start
    /// date after today) and Someday ones included. The tasks of its sub-projects count
    /// for the sub-project. A project without open tasks is absent; use ``count(for:)``.
    /// Tasks of a deleted project are not counted.
    public var projects: [ProjectID: Int]

    /// Completed history for visible projects, using the same exclusions as Completed.
    /// `nil` while it is not known: the streams of open counts leave it out, and the
    /// history has a stream of its own.
    public var completedProjects: [ProjectID: Int]?

    public init(
        inbox: Int = 0, today: Int = 0, overdue: Int = 0, projects: [ProjectID: Int] = [:],
        completedProjects: [ProjectID: Int]? = nil
    ) {
        self.inbox = inbox
        self.today = today
        self.overdue = overdue
        self.projects = projects
        self.completedProjects = completedProjects
    }

    /// The open counts alone, as their streams yield them.
    public var withoutCompleted: OpenTaskCounts {
        var counts = self
        counts.completedProjects = nil
        return counts
    }

    /// No open tasks anywhere.
    public static let zero = OpenTaskCounts()

    /// The open tasks of one project (0 for a project without any).
    public func count(for project: ProjectID) -> Int {
        projects[project] ?? 0
    }

    /// The completed share of this project's own tasks. Nil until the history has loaded.
    /// A known empty project displays 0%.
    public func progress(for project: ProjectID) -> Double? {
        completedProjects.map { completed in
            let done = Double(completed[project, default: 0])
            let total = done + Double(count(for: project))
            return total > 0 ? done / total : 0
        }
    }

    /// The Completed list's history grouped by project. Pass visible tasks, including
    /// any completed subtasks that are omitted from the open lists.
    public static func completedByProject(_ tasks: some Sequence<TaskItem>) -> [ProjectID: Int] {
        var counts: [ProjectID: Int] = [:]
        for task in tasks where CompletedList.contains(task, in: .all) {
            if let project = task.projectID {
                counts[project, default: 0] += 1
            }
        }
        return counts
    }

    /// Counts `tasks`. Today and Overdue follow ``TodayBucketing`` with `now` and
    /// `calendar`. Pass only tasks the lists would show (a store leaves out the tasks of
    /// deleted projects first).
    public static func counting(
        _ tasks: some Sequence<TaskItem>,
        now: Date,
        calendar: Calendar,
        archivedProjects: Set<ProjectID> = []
    ) -> OpenTaskCounts {
        var counts = OpenTaskCounts(completedProjects: [:])
        for task in tasks where !task.isDeleted {
            if task.isCompleted {
                if let project = task.projectID, CompletedList.isCompletion(task) {
                    counts.completedProjects?[project, default: 0] += 1
                }
                continue
            }
            if task.isInInbox { counts.inbox += 1 }
            if let projectID = task.projectID {
                counts.projects[projectID, default: 0] += 1
            }
            // Today and Upcoming leave out the tasks of archived projects, and the counts
            // follow the lists (issue #418).
            if let projectID = task.projectID, archivedProjects.contains(projectID) { continue }
            switch TodayBucketing.todayGroup(for: task, now: now, calendar: calendar) {
            case .overdue:
                counts.overdue += 1
                counts.today += 1
            case .today, .evening:
                counts.today += 1
            case nil:
                break
            }
        }
        return counts
    }
}
