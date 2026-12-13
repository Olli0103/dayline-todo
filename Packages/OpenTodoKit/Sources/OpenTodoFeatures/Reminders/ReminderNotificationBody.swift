import Foundation
import OpenTodoModel

/// The project a reminder notification names in its second line (issue #416).
public enum ReminderNotificationProject: Hashable, Sendable {
    /// The task has no project: "Inbox".
    case inbox
    /// The task's project, by its name.
    case named(String)

    /// The project of `task` among `projects`, or `nil` when its name cannot be shown: it is
    /// end-to-end encrypted, or the project is not known on this device.
    public init?(task: TaskItem, projects: [ProjectID: Project]) {
        guard let projectID = task.projectID else {
            self = .inbox
            return
        }
        guard let name = projects[projectID]?.name, !EncryptedValue.isEncrypted(name) else { return nil }
        self = .named(name)
    }
}

/// The words of the second line that are not the system's: the app reads them from its
/// String Catalog (`Reminders` table), tests pass their own.
public struct ReminderNotificationWords: Hashable, Sendable {
    public var today: String
    public var tomorrow: String
    public var inbox: String

    public init(today: String, tomorrow: String, inbox: String) {
        self.today = today
        self.tomorrow = tomorrow
        self.inbox = inbox
    }
}

/// The second line of a reminder notification (issue #416, owner decision 2026-12-12): the
/// task's due time, relative and localized ("Today 13:15", "Tomorrow 9:00", otherwise the
/// date), then " · " and the project ("Inbox" without one).
///
/// - The time follows `locale`, which on a device carries the system's 12/24-hour setting.
/// - A due date without a time shows the day only.
/// - The project is part of the request only when "Show task titles" is on and its name
///   is not encrypted (``ReminderNotificationRequest/init(_:showsTitles:account:)``);
///   otherwise the line is the time alone.
/// - A snoozed notification shows the same due time, seen from the time it is shown again.
public enum ReminderNotificationBody {
    /// The line for `request`, as read at `shownAt` (when the notification is delivered:
    /// the reminder's `fire_at`, or the time it was snoozed to).
    public static func text(
        for request: ReminderNotificationRequest, shownAt: Date, calendar: Calendar, locale: Locale,
        words: ReminderNotificationWords
    ) -> String {
        let when = when(request, shownAt: shownAt, calendar: calendar, locale: locale, words: words)
        switch request.project {
        case nil: return when
        case .inbox?: return when + " · " + words.inbox
        case .named(let name)?: return when + " · " + name
        }
    }

    /// The line of a snoozed notification: the task's due time, not the snooze's.
    public static func text(
        for snooze: SnoozedReminderRequest, calendar: Calendar, locale: Locale, words: ReminderNotificationWords
    ) -> String {
        text(for: snooze.reminder, shownAt: snooze.fireAt, calendar: calendar, locale: locale, words: words)
    }

    /// The due time of the request; a request without one (a task with no due date, or a
    /// notification of a build before issue #416) shows the reminder's own time.
    private static func when(
        _ request: ReminderNotificationRequest, shownAt: Date, calendar: Calendar, locale: Locale,
        words: ReminderNotificationWords
    ) -> String {
        let today = CalendarDay(shownAt, in: calendar)
        guard let due = request.due else {
            let day = dayText(CalendarDay(request.fireAt, in: calendar), today: today, calendar, locale, words)
            return day + " " + timeText(request.fireAt, calendar, locale)
        }
        let local = due.local(in: calendar)
        let day = dayText(local.date, today: today, calendar, locale, words)
        guard let time = local.time,
            let instant = calendar.date(
                from: DateComponents(
                    year: local.date.year, month: local.date.month, day: local.date.day, hour: time.hour,
                    minute: time.minute))
        else { return day }
        return day + " " + timeText(instant, calendar, locale)
    }

    /// "Today", "Tomorrow", else the weekday, day and month ("Mon, Dec 14"), with the year
    /// when it is not today's.
    private static func dayText(
        _ day: CalendarDay, today: CalendarDay, _ calendar: Calendar, _ locale: Locale,
        _ words: ReminderNotificationWords
    ) -> String {
        if day == today { return words.today }
        if day == today.adding(days: 1) { return words.tomorrow }
        // Noon, so the day is the same whatever the zone's rules do at midnight.
        guard
            let date = calendar.date(
                from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
        else { return day.description }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).day().month(.abbreviated)
        if day.year != today.year { style = style.year() }
        return date.formatted(style)
    }

    private static func timeText(_ date: Date, _ calendar: Calendar, _ locale: Locale) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }
}
