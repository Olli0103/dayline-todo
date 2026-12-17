import Foundation
import OpenTodoModel

/// Resolves When choices (``WhenChoice``) into days, task edits and commands, with an
/// injected clock, calendar and time zone. Pure: nothing here reads the system clock or
/// the current calendar.
///
/// **Days.** Today and Tomorrow are calendar days in `calendar`'s zone, and the day
/// begins at the account's day start (``dayStartMinutes``, `user_prefs.day_start`) as in
/// the Today list: with 04:30, at 02:00 on Thursday Today is still Wednesday and Tomorrow
/// is Thursday (issue #139).
/// - **Next Week** is "the first day of next week (Monday unless you start your week on
///   Sunday or Saturday)" (upstream docs/quick-add.md v1.15.0, `next week`), counted from
///   the account's week start when the client knows it, else the device calendar's
///   (``WhenWeekStart``). On the first day of a week it is a week later.
/// - **Weekend**: upstream offers **This weekend** in the same lists ("**Today**,
///   **Tomorrow**, **This weekend** and **Next week** each with its date",
///   docs/phone-screens.md and docs/dates-and-times.md v1.15.0) but does not say which
///   day it sets. Owner decision (2026-12-07): the next ``weekend`` day, Saturday unless
///   the user chooses another (``WhenPreferences/weekendDay``), whatever the device
///   calendar's weekend is. On that day itself Weekend is today (issue #406: on a
///   Saturday it used to offer the Saturday a week later), so the picker leaves it out
///   and Today is the one choice for the day. The day after, it is the coming one.
/// - "never two for one day" (docs/phone-screens.md): a dated quick choice whose day an
///   earlier one already names is left out of ``options(_:)`` (on a Friday, Weekend is
///   Tomorrow; on a Saturday, Weekend is Today). This Evening is a part of today, not a second Today, so it stays.
///
/// **Edits.** See ``WhenChoice`` for the fields each choice writes.
public struct WhenPlanner: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var weekStart: WhenWeekStart
    /// The weekday Weekend sets.
    public var weekend: WhenWeekendDay
    /// When a new day begins, in minutes after midnight (0…360): the account's day start
    /// (``Repository/dayStartMinutes``). A time before it counts as the previous day.
    public var dayStartMinutes: Int

    public init(
        now: Date, calendar: Calendar, weekStart: WhenWeekStart = .system, weekend: WhenWeekendDay = .default,
        dayStartMinutes: Int = 0
    ) {
        self.now = now
        self.calendar = calendar
        self.weekStart = weekStart
        self.weekend = weekend
        self.dayStartMinutes = dayStartMinutes
    }

    // MARK: - Days

    /// The account's day start as the shared rule.
    public var dayStart: DayStart { DayStart(minutes: dayStartMinutes) }

    /// `now` moved back by the day start (``DayStart/accountTime(_:in:)``): an instant
    /// whose calendar day is today, as the lists' rules take it (`LiveRepository` hands
    /// them the same).
    public var dayNow: Date { dayStart.accountTime(now, in: calendar) }

    /// Today in `calendar`'s zone, from the day start on.
    public var today: CalendarDay { dayStart.day(of: now, in: calendar) }

    /// The first day of next week.
    public var nextWeekDay: CalendarDay {
        next(weekStart.firstWeekday(in: calendar))
    }

    /// The coming ``weekend`` day: today when today is that weekday (issue #406), else
    /// the next one after today.
    public var weekendDay: CalendarDay {
        calendar.component(.weekday, from: dayNow) == weekend.rawValue ? today : next(weekend.rawValue)
    }

    /// The next day after today that is `weekday` (1 = Sunday … 7 = Saturday): a week
    /// later when today is that weekday.
    private func next(_ weekday: Int) -> CalendarDay {
        let days = (weekday - calendar.component(.weekday, from: dayNow) + 7) % 7
        return today.adding(days: days == 0 ? 7 : days)
    }

    /// The due day `choice` sets; `nil` for Someday and No Date.
    public func day(for choice: WhenChoice) -> CalendarDay? {
        switch choice {
        case .today, .thisEvening: today
        case .tomorrow: today.adding(days: 1)
        case .weekend: weekendDay
        case .nextWeek: nextWeekDay
        case .someday, .noDate: nil
        case let .date(day): day
        }
    }

    /// The quick choices to offer, in order, with their days: `choices` without a dated
    /// choice whose day an earlier dated choice already names.
    public func options(_ choices: [WhenChoice] = WhenChoice.taskQuickChoices) -> [WhenOption] {
        var named: Set<CalendarDay> = []
        var result: [WhenOption] = []
        for choice in choices {
            let day = day(for: choice)
            switch choice {
            case .today, .tomorrow, .weekend, .nextWeek, .date:
                guard let day, named.insert(day).inserted else { continue }
            case .thisEvening, .someday, .noDate:
                break
            }
            result.append(WhenOption(choice: choice, day: day))
        }
        return result
    }

    // MARK: - Edits

    /// The due date a dated choice gives a task whose due date is now `existing`; `nil`
    /// for Someday and No Date.
    ///
    /// With ``WhenTime/keep``, a timed due keeps its time; a zoned one keeps the wall time
    /// the viewer sees, moved to the new day in the viewer's zone, and is written back in
    /// its own zone, so it lands on that day for the viewer.
    ///
    /// With ``WhenTime/at(_:)`` the time is the one the viewer picked on their own clock:
    /// the picker shows a zoned due in the viewer's zone (``Due/local(in:)``). A zoned due
    /// gets the instant of that day and time in the viewer's zone, written in its own zone
    /// (finding C-2: 16:00 picked in Berlin for a New York task is 10:00 New York, not
    /// 16:00). A floating or new due stores the picked time as it is.
    public func due(for choice: WhenChoice, time: WhenTime = .keep, existing: Due?) -> Due? {
        guard let day = day(for: choice) else { return nil }
        switch time {
        case .allDay:
            return .allDay(day)
        case let .at(wallTime):
            guard let existing, existing.isZoned, let zone = existing.timeZone,
                let instant = day.instant(at: wallTime, in: calendar)
            else {
                return Due(date: day, time: wallTime, timeZoneIdentifier: existing?.timeZoneIdentifier)
            }
            return Self.due(at: instant, in: zone, identifier: existing.timeZoneIdentifier, fallback: (day, wallTime))
        case .keep:
            guard let existing, let wallTime = existing.time else { return .allDay(day) }
            guard let instant = existing.zonedInstant, let zone = existing.timeZone else {
                return Due(date: day, time: wallTime, timeZoneIdentifier: existing.timeZoneIdentifier)
            }
            let localDay = existing.local(in: calendar).date
            // Gregorian days: `day` and the result are stored dates.
            let gregorian = calendar.storage
            guard let moved = gregorian.date(byAdding: .day, value: localDay.days(until: day), to: instant) else {
                return Due(date: day, time: wallTime, timeZoneIdentifier: existing.timeZoneIdentifier)
            }
            return Self.due(at: moved, in: zone, identifier: existing.timeZoneIdentifier, fallback: (day, wallTime))
        }
    }

    /// The zoned due of `instant`: its Gregorian date and wall time in `zone`, which
    /// `identifier` names. `fallback` fills a field Foundation does not return.
    private static func due(
        at instant: Date, in zone: TimeZone, identifier: String?, fallback: (day: CalendarDay, time: WallTime)
    ) -> Due {
        var zoned = Calendar(identifier: .gregorian)
        zoned.timeZone = zone
        let c = zoned.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
        return Due(
            date: CalendarDay(
                year: c.year ?? fallback.day.year, month: c.month ?? fallback.day.month, day: c.day ?? fallback.day.day),
            time: WallTime(hour: c.hour ?? fallback.time.hour, minute: c.minute ?? fallback.time.minute),
            timeZoneIdentifier: identifier)
    }

    /// `task` as `choice` leaves it (see ``WhenChoice`` for the fields).
    ///
    /// Someday and every dated choice clear a time sector: "setting a do-on date, a start
    /// date or Someday from the app SHALL clear the sector in the same batch" (upstream
    /// openspec/specs/time-sectors/spec.md v1.15.0, "One when at a time";
    /// ``Command/clearingSector(current:)``).
    public func edited(_ task: TaskItem, choice: WhenChoice, time: WhenTime = .keep) -> TaskItem {
        var edited = task
        switch choice {
        case .someday:
            edited.start = .someday
            edited.due = nil
            edited.sector = nil
        case .noDate:
            edited.due = nil
        case .today, .thisEvening, .tomorrow, .weekend, .nextWeek, .date:
            guard let due = due(for: choice, time: time, existing: task.due) else { return task }
            edited.due = due
            edited.sector = nil
            if edited.start == .someday { edited.start = nil }
            if let part = Self.partOfDay(for: choice, task: task) {
                let pair = PartOfDay.fields(part)
                edited.evening = pair.evening
                edited.dayPart = pair.dayPart
            }
        }
        return edited
    }

    /// The one `update` command that applies `choice` to `task`, or `nil` when nothing
    /// changes. Its inverse restores every field it wrote, which is how undo works.
    ///
    /// This Evening, and Today on a task in This Evening, set a part of the day, so they
    /// write `evening` and `day_part` together (``TaskChanges/setPartOfDay(_:current:)``):
    /// "Every client SHALL set a part by writing `day_part` and `evening` together in one
    /// batch" (upstream openspec/specs/day-parts/spec.md v1.15.0, "Day part field"). The
    /// other choices keep the part: "The part SHALL be kept when the task is rescheduled"
    /// (same requirement). A dated choice on a task with a time sector clears the sector
    /// (``Command/clearingSector(current:)``).
    public func command(
        for task: TaskItem, choice: WhenChoice, time: WhenTime = .keep, id: CommandID = .generate()
    ) -> Command? {
        var changes = TaskChanges(from: task, to: edited(task, choice: choice, time: time))
        if let part = Self.partOfDay(for: choice, task: task) { changes.setPartOfDay(part, current: task) }
        guard !changes.isEmpty else { return nil }
        return Command.update(id: id, taskID: task.id, changes: changes).resolved(current: task)
    }

    /// The part of the day `choice` sets on `task`: Evening for This Evening, Any time
    /// (`.some(nil)`) for Today on a task in This Evening; `nil` when it sets none.
    private static func partOfDay(for choice: WhenChoice, task: TaskItem) -> PartOfDay?? {
        switch choice {
        case .thisEvening: .some(.evening)
        case .today: task.evening ? .some(nil) : nil
        default: nil
        }
    }

    /// `true` when `task` is already planned as `choice` says (for a checkmark and the
    /// VoiceOver "selected" trait).
    public func isCurrent(_ choice: WhenChoice, for task: TaskItem) -> Bool {
        let dueDay = task.due?.local(in: calendar).date
        switch choice {
        case .today: return dueDay == today && !task.evening
        case .thisEvening: return dueDay == today && task.evening
        case .someday: return task.isSomeday
        case .noDate: return task.due == nil && !task.isSomeday
        case .tomorrow, .weekend, .nextWeek, .date:
            guard let day = day(for: choice) else { return false }
            return dueDay == day
        }
    }

    // MARK: - Text

    /// The day as VoiceOver reads it: "Tuesday 8 December" (en-GB), "Dienstag,
    /// 8. Dezember" (de); with the year when it is not this year.
    public func longDate(_ day: CalendarDay, locale: Locale) -> String {
        format(day, locale: locale) { style in
            style.weekday(.wide).day().month(.wide)
        }
    }

    /// The day as a quick choice shows it under its name: "Tue 8 Dec", "Di. 8. Dez.".
    public func shortDate(_ day: CalendarDay, locale: Locale) -> String {
        format(day, locale: locale) { style in
            style.weekday(.abbreviated).day().month(.abbreviated)
        }
    }

    /// What a compact quick choice shows beside its name (issue #406): the weekday of
    /// Tomorrow, Weekend and Next Week ("Sat", "Sa."), which says what the name leaves
    /// open (which day the weekend or the week starts on). `nil` for the other choices:
    /// Today and This Evening need no date, and the calendar below shows the rest.
    /// VoiceOver still reads every dated choice with its full date
    /// (``accessibilityLabel(for:title:locale:)``).
    public func compactDetail(for option: WhenOption, locale: Locale) -> String? {
        switch option.choice {
        case .tomorrow, .weekend, .nextWeek:
            guard let day = option.day else { return nil }
            return format(day, locale: locale, addsYear: false) { $0.weekday(.abbreviated) }
        case .today, .thisEvening, .someday, .date, .noDate:
            return nil
        }
    }

    /// What VoiceOver says for an option: its name and the date it means ("Tomorrow,
    /// Tuesday 8 December" / "Morgen, Dienstag, 8. Dezember"); Someday and No Date by
    /// name alone; a calendar date by its date.
    ///
    /// - Parameter title: the choice's localized name (``WhenChoice/titleKey`` in the
    ///   `When` String Catalog); ignored for a calendar date.
    public func accessibilityLabel(for option: WhenOption, title: String, locale: Locale) -> String {
        guard let day = option.day else { return title }
        if case .date = option.choice { return longDate(day, locale: locale) }
        return "\(title), \(longDate(day, locale: locale))"
    }

    private func format(
        _ day: CalendarDay,
        locale: Locale,
        addsYear: Bool = true,
        fields: (Date.FormatStyle) -> Date.FormatStyle
    ) -> String {
        var calendar = calendar
        calendar.locale = locale
        // Noon: the same day in every zone the formatter might fall back to.
        guard let date = day.instant(in: calendar) else { return day.description }
        var style = fields(Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar,
                                            timeZone: calendar.timeZone))
        if addsYear, day.year != today.year { style = style.year() }
        return date.formatted(style)
    }
}
