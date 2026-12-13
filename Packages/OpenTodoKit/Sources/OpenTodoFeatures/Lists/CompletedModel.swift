import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The Completed list (issue #89, docs/ux-concept.md §6.3, owner decision Q8): every
/// completed task of the local copy, newest first, grouped by the account's day it was
/// completed (Today, Yesterday, then dates; the day begins at the day start); or, with
/// ``CompletedScope/project(_:)``, one project's completed tasks for its "Show completed".
///
/// It reads the local copy only (``Repository/completed(_:limit:)``), so it works
/// offline. It asks for one page (``CompletedList/pageSize``) and grows it with
/// ``showMore()``, so a long history is not decoded on every change (issue #168). The
/// circle reopens a task (`completed_at` and `completed_by` null), with the usual undo
/// toast. Since issue #221 that includes a done occurrence record (it becomes an open
/// occurrence of its date) and a repeating series that ended; a skipped record is not
/// listed (``CompletedList/isCompletion(_:)``, issue #83). Should
/// the repository ever refuse a reopening, ``reopenRefusal(for:)`` says why the circle is
/// off and no write is made (docs/architecture.md, "Writes this client refuses").
@Observable
@MainActor
public final class CompletedModel {
    public let scope: CompletedScope
    /// The latest page: the most recently completed tasks, newest first, at most
    /// ``limit``.
    public private(set) var tasks: [TaskItem] = []
    /// How many completed tasks the scope holds, those not shown yet included.
    public private(set) var totalCount = 0
    /// How many tasks the list asks for: one page, plus one for each ``showMore()``.
    public private(set) var limit = CompletedList.pageSize
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var limits: AsyncStream<Int>.Continuation?
    @ObservationIgnored private var activeRun: UUID?

    public init(
        scope: CompletedScope,
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.scope = scope
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.now = now
        self.calendar = calendar
    }

    /// The tasks of the page by the account's day they were completed (it begins at the
    /// day start, ``Repository/dayStartMinutes``, as in Today), newest day first.
    public var days: [CompletedDay] {
        CompletedList.days(tasks, calendar: calendar, dayStartMinutes: repository.dayStartMinutes)
    }

    /// Today in the list's calendar, for the day headings (``CompletedSchedule``): the
    /// account's day, so a task completed at 01:00 with a 04:30 day start is under Today
    /// until 04:30, like the Watch's completed rows.
    public var today: CalendarDay {
        DayStart(minutes: repository.dayStartMinutes).day(of: now(), in: calendar)
    }

    /// `true` when the scope holds more completed tasks than the list shows: offer "Show
    /// More".
    public var hasMore: Bool { totalCount > tasks.count }

    /// `true` after ``showMore()`` until the longer page has arrived.
    public var isLoadingMore: Bool { hasLoaded && tasks.count < min(limit, totalCount) }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: tasks.isEmpty, status: status.status)
    }

    /// Observes the completed tasks until the calling task is cancelled, asking again
    /// with every new ``limit``. Only the latest limit is observed.
    public func run() async {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let run = UUID()
        activeRun = run
        limits = continuation
        continuation.yield(limit)
        var current: Task<Void, Never>?
        for await limit in stream {
            current?.cancel()
            current = Task { await self.observe(limit: limit) }
        }
        current?.cancel()
        if activeRun == run { limits = nil }
    }

    /// Asks for one more page (``CompletedList/pageSize``) when there is more to show.
    /// The rows shown stay until the longer page arrives.
    public func showMore() {
        guard hasMore else { return }
        limit += CompletedList.pageSize
        limits?.yield(limit)
    }

    private func observe(limit: Int) async {
        for await page in repository.completed(scope, limit: limit) {
            guard !Task.isCancelled else { return }
            tasks = page.tasks
            totalCount = page.totalCount
            hasLoaded = true
        }
    }

    /// Reopens a completed task with the undo toast ("Marked as not done: …").
    /// - Returns: `true` when the change was stored; `false` for an open task, for one
    ///   this client cannot reopen (``reopenRefusal(for:)``, nothing is written), or when
    ///   the write failed (kept for Retry, like every write).
    @discardableResult
    public func reopen(_ task: TaskItem) async -> Bool {
        guard task.isCompleted, Self.reopenRefusal(for: task) == nil else { return false }
        return await undo.toggleCompletion(of: task, playsFeedback: false)
    }

    /// Why the circle cannot reopen `task`, or `nil` when it can: the same rule the
    /// repository applies to the write (``TaskItem/unsupportedWrite(for:)``), so the list
    /// never offers a write that would be refused.
    public static func reopenRefusal(for task: TaskItem) -> UnsupportedWrite? {
        guard let command = Command.uncomplete(task) else { return nil }
        return task.unsupportedWrite(for: command)
    }

    /// The project name a row shows.
    public func projectName(for task: TaskItem) -> String? {
        projects.name(for: task.projectID)
    }
}

/// How a day of the Completed list is named (``CompletedSchedule/title(for:today:)``).
public enum CompletedDayTitle: Hashable, Sendable {
    case today
    case yesterday
    /// The weekday, for the five days before yesterday ("Monday").
    case weekday
    /// The date; with the year when it is not this year's.
    case date(showsYear: Bool)
}

/// Names the days of the Completed list: "Today", "Yesterday", the weekday within the
/// last week, then the date (with the year once it is another year's).
public enum CompletedSchedule {
    public static func title(for day: CalendarDay, today: CalendarDay) -> CompletedDayTitle {
        if day == today { return .today }
        if day == today.adding(days: -1) { return .yesterday }
        if day < today, day >= today.adding(days: -6) { return .weekday }
        return .date(showsYear: day.year != today.year)
    }
}

/// Where the device keeps per-project display choices that are not synced.
public enum CompletedPreferences {
    /// The `UserDefaults` key of a project's "Show completed" switch on this device (not
    /// synced: the server has no such setting). Off when missing.
    public static func showsCompletedKey(for projectID: ProjectID) -> String {
        "project.showsCompleted.\(projectID.rawValue)"
    }
}

/// Every project's "Show Completed" switch on this device, read and written in one
/// place (issue #168), so the Mac's View › Show Completed and the project's list always
/// agree. Kept in `defaults` under ``CompletedPreferences/showsCompletedKey(for:)``, the
/// key the iPhone's `@AppStorage` uses; off when missing. Not synced.
@Observable
@MainActor
public final class CompletedVisibility {
    @ObservationIgnored private let defaults: UserDefaults
    /// Bumped on every write, so views that read a switch see the change.
    private var revision = 0

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether the project shows its completed tasks below the open ones.
    public func showsCompleted(in projectID: ProjectID) -> Bool {
        _ = revision
        return defaults.bool(forKey: CompletedPreferences.showsCompletedKey(for: projectID))
    }

    public func setShowsCompleted(_ shows: Bool, in projectID: ProjectID) {
        defaults.set(shows, forKey: CompletedPreferences.showsCompletedKey(for: projectID))
        revision += 1
    }

    /// Turns the project's switch over.
    public func toggle(in projectID: ProjectID) {
        setShowsCompleted(!showsCompleted(in: projectID), in: projectID)
    }
}

extension TaskLists {
    /// A model for the Completed list (``CompletedScope/all``) or one project's
    /// completed tasks.
    public func completedModel(_ scope: CompletedScope = .all) -> CompletedModel {
        CompletedModel(
            scope: scope, repository: repository, undo: undo, status: status, projects: projects, now: now)
    }
}
