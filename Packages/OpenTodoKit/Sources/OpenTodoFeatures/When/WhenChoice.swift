import Foundation
import OpenTodoModel

/// One answer of the **When** picker (WP-37b, issue #86; docs/ux-concept.md §3.2
/// "When"): the one planning control used by every scheduling path.
///
/// Each choice changes only the planning fields it names, in one `update` command whose
/// inverse restores them (``WhenPlanner/command(for:choice:time:)``):
///
/// | Choice | `due` | `evening` | `start` |
/// |---|---|---|---|
/// | ``today`` | today | off (with `day_part: null` when it was on) | – |
/// | ``thisEvening`` | today | on, with `day_part: null` | – |
/// | ``tomorrow``, ``weekend``, ``nextWeek``, ``date(_:)`` | that day | kept | – |
/// | ``someday`` | cleared | kept | `"someday"` |
/// | ``noDate`` | cleared | kept | – |
///
/// A dated choice on a task in Someday also clears `start`: "Giving it a due date or a
/// start date brings it back" (upstream docs/deadlines-and-start-dates.md v1.15.0;
/// ``Command/bringingBackFromSomeday(current:)``). Someday clears the due date as the
/// official app does (``Command/setStart(_:to:id:)``).
///
/// Picking a date keeps the task's time ("A tap sets the date and closes the sheet; a
/// task keeps its time", upstream docs/phone-screens.md v1.15.0) and its day part ("Outside
/// Today the part is a chip on the row (**Tomorrow · morning**)", docs/day-parts.md), so
/// only Today and This Evening switch the evening flag: they are the two parts of today.
/// Switching it writes the part of the day as upstream's pair of `evening` and `day_part`
/// (issue #166, ``WhenPlanner/command(for:choice:time:id:)``). A dated choice or Someday
/// on a task with a time sector also clears the sector (``Command/clearingSector(current:)``).
public enum WhenChoice: Hashable, Sendable {
    case today
    case thisEvening
    case tomorrow
    /// The next weekend day after today: Saturday unless the user chose another
    /// (``WhenPlanner/weekendDay``, ``WhenPreferences/weekendDay``).
    case weekend
    /// The first day of next week (``WhenPlanner/nextWeekDay``).
    case nextWeek
    /// Parks the task: `start: "someday"`, no due date.
    case someday
    /// A day picked in the calendar.
    case date(CalendarDay)
    /// Removes the due date.
    case noDate

    /// The quick choices of the picker, in grid order (two columns: Today and This
    /// Evening, Tomorrow and Weekend, Next Week and Someday). Tomorrow is right below
    /// Today, so the Mac's ⌘S ↓ ↩ picks it. Quick Add's date chip offers the same
    /// (``QuickAddModel/applyWhen(_:time:weekStart:weekend:)``).
    public static let taskQuickChoices: [WhenChoice] = [.today, .thisEvening, .tomorrow, .weekend, .nextWeek, .someday]

    /// The key of the choice's name in the app's `When` String Catalog
    /// (App/Shared/When/When.xcstrings); `nil` for a calendar date, which is named by
    /// its date.
    public var titleKey: String? {
        switch self {
        case .today: "Today"
        case .thisEvening: "This Evening"
        case .tomorrow: "Tomorrow"
        case .weekend: "Weekend"
        case .nextWeek: "Next Week"
        case .someday: "Someday"
        case .date: nil
        case .noDate: "No Date"
        }
    }

    /// The key, in the `When` String Catalog, of what the undo toast and VoiceOver say
    /// after this choice (``UndoAction/scheduled(_:)``): "Moved to Tomorrow". A calendar
    /// date's text takes the date as its argument ("Moved to %@").
    public var undoTextKey: String {
        switch self {
        case .today: "Moved to Today"
        case .thisEvening: "Moved to This Evening"
        case .tomorrow: "Moved to Tomorrow"
        case .weekend: "Moved to the Weekend"
        case .nextWeek: "Moved to Next Week"
        case .someday: "Moved to Someday"
        case .date: "Moved to %@"
        case .noDate: "Due date removed"
        }
    }

    /// The key, in the `When` String Catalog, of the Mac's undo action name after this
    /// choice: Edit › Undo Move to Tomorrow.
    public var undoActionNameKey: String {
        switch self {
        case .today: "Move to Today"
        case .thisEvening: "Move to This Evening"
        case .tomorrow: "Move to Tomorrow"
        case .weekend: "Move to the Weekend"
        case .nextWeek: "Move to Next Week"
        case .someday: "Move to Someday"
        case .date: "Move to Date"
        case .noDate: "Remove Due Date"
        }
    }

    /// The SF Symbol of the choice (docs/ux-concept.md §3.2 "When").
    public var symbolName: String {
        switch self {
        case .today: "sun.max"
        case .thisEvening: "moon.stars"
        case .tomorrow: "sunrise"
        case .weekend: "sofa"
        case .nextWeek: "calendar.badge.clock"
        case .someday: "archivebox"
        case .date: "calendar"
        case .noDate: "calendar.badge.minus"
        }
    }

    /// A stable name for accessibility identifiers and tests ("tomorrow", "date-2026-12-08").
    public var identifier: String {
        switch self {
        case .today: "today"
        case .thisEvening: "this-evening"
        case .tomorrow: "tomorrow"
        case .weekend: "weekend"
        case .nextWeek: "next-week"
        case .someday: "someday"
        case let .date(day): "date-\(day)"
        case .noDate: "no-date"
        }
    }
}

/// The time of day a dated choice sets.
public enum WhenTime: Hashable, Sendable {
    /// Keeps the task's time and time zone (an all-day task stays all-day).
    case keep
    /// No time: an all-day due date.
    case allDay
    /// This wall-clock time: floating ("a time is the time on the clock where you are",
    /// upstream docs/dates-and-times.md v1.15.0), or in the zone the task's due date
    /// already had.
    case at(WallTime)
}

/// The first day of the week that Next Week counts from: the account's
/// `user_prefs.week_start` (``WeekStart``), read through ``Repository/weekStart()``. Until
/// it has been read, and for an account without the setting, ``WeekStart/system``: the
/// device calendar's first weekday.
public typealias WhenWeekStart = WeekStart

/// A choice as the picker offers it, with the day it means today.
public struct WhenOption: Identifiable, Hashable, Sendable {
    public let choice: WhenChoice
    /// The due day it sets; `nil` for Someday and No Date.
    public let day: CalendarDay?

    public init(choice: WhenChoice, day: CalendarDay?) {
        self.choice = choice
        self.day = day
    }

    public var id: String { choice.identifier }
}
