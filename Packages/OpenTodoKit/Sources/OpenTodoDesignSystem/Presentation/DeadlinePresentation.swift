import Foundation
import OpenTodoModel

/// A task's deadline as the task row shows it: `flag.checkered` and the deadline's day
/// relative to today (docs/ux-concept.md §3.2 and §4.4: "⚑ Deadline today",
/// "⚑ Deadline in 3 days"). Pure, so it is tested on Linux.
///
/// A deadline is a floating day (``TaskItem/deadline``), compared with today in the
/// viewer's calendar.
///
/// - Today and tomorrow: "Deadline today", "Deadline tomorrow", tinted orange (the
///   deadline is due within a day; ``tone`` is ``Tone/soon``).
/// - Two to six days ahead: "Deadline in 3 days". Later: the date ("Deadline Fri 20
///   Mar"), with the year when it is not the current one.
/// - Passed, task open: "Deadline passed yesterday", "Deadline passed 3 days ago",
///   tinted with the overdue colour (``Tone/passed``). The words say it; the colour
///   only adds to it.
/// - Passed, task done: never called passed ("Deadline yesterday", or the date).
/// - Under the Upcoming heading of the deadline's own day (``TaskRowContext``), the
///   heading says the day, so the row only says "Deadline": a deadline-only task listed
///   on its deadline day still says why it is there. VoiceOver still reads the full
///   text, as the heading is not part of the row.
/// - ``shortText`` leaves out the word "Deadline", for a row too narrow for the full
///   text on one line ("In 3 days", "Passed yesterday", "20 Mar"): `flag.checkered`
///   stands for it there, a passed deadline still says "Passed", and VoiceOver reads
///   the full text.
public struct DeadlinePresentation: Hashable, Sendable {
    /// How the deadline stands, for its colour.
    public enum Tone: String, Hashable, Sendable {
        /// More than a day away, or the task is done: the row's secondary text colour.
        case neutral
        /// Today or tomorrow, task open: orange.
        case soon
        /// Before today, task open: the overdue colour.
        case passed
    }

    /// The SF Symbol of a deadline (docs/ux-concept.md §4.4).
    public static let symbolName = "flag.checkered"

    /// What the row shows: "Deadline in 3 days", or just "Deadline" under the
    /// deadline's own day.
    public var text: String
    /// ``text`` without the word "Deadline" ("In 3 days", "Passed yesterday"), or `nil`
    /// when there is no shorter form (just "Deadline").
    public var shortText: String?
    /// The compact visual date underneath the Overdue group heading.
    public var overdueGroupText: String?
    /// What VoiceOver reads: always with the day ("Deadline in 3 days").
    public var accessibilityLabel: String
    public var tone: Tone
    /// Days from today to the deadline: 0 today, 1 tomorrow, negative once it has passed.
    public var daysFromToday: Int
    public var symbolName: String { Self.symbolName }

    /// `true` when the deadline has passed and the task is open.
    public var isPassed: Bool { tone == .passed }

    /// The German AX chip puts the two words on separate lines so the date stays whole.
    /// The visible wording and the VoiceOver value still come from the same translation.
    public func chipText(locale: Locale, accessibilitySize: Bool) -> String {
        let value = shortText ?? text
        guard accessibilitySize, isPassed, daysFromToday == -1, locale.language.languageCode?.identifier == "de",
            let breakAt = value.firstIndex(of: " ")
        else { return value }
        return String(value[..<breakAt]) + "\n" + value[value.index(after: breakAt)...]
    }

    /// - Parameters:
    ///   - deadline: The deadline day.
    ///   - now: The current instant.
    ///   - calendar: The viewer's calendar and time zone.
    ///   - locale: Language of the words and format of dates and numbers.
    ///   - isCompleted: Whether the task is done; a done task's deadline never passes.
    ///   - omittingDay: The day the surrounding list names (an Upcoming day heading),
    ///     or `nil`. A deadline on that day shows only "Deadline".
    public init(
        deadline: CalendarDay,
        now: Date,
        calendar: Calendar,
        locale: Locale = .current,
        isCompleted: Bool = false,
        omittingDay: CalendarDay? = nil,
        underOverdueHeading: Bool = false
    ) {
        self.init(
            deadline: deadline, today: CalendarDay(now, in: calendar), calendar: calendar, locale: locale,
            isCompleted: isCompleted, omittingDay: omittingDay, underOverdueHeading: underOverdueHeading)
    }

    /// The same, for a caller that already knows today's day (the task detail's chip,
    /// which counts from the account's day start): the one source of every deadline
    /// text, so the row and the detail say the same ("Passed yesterday", design review
    /// D-6).
    public init(
        deadline: CalendarDay,
        today: CalendarDay,
        calendar: Calendar,
        locale: Locale = .current,
        isCompleted: Bool = false,
        omittingDay: CalendarDay? = nil,
        underOverdueHeading: Bool = false
    ) {
        let text = Localizer(locale: locale)
        let days = today.days(until: deadline)
        daysFromToday = days

        if isCompleted {
            tone = .neutral
        } else if days < 0 {
            tone = .passed
        } else {
            tone = days <= 1 ? .soon : .neutral
        }

        let full: String
        let short: String
        switch days {
        case 0: (full, short) = (text(.deadlineToday), text(.today))
        case 1: (full, short) = (text(.deadlineTomorrow), text(.tomorrow))
        case 2...6: (full, short) = (text(.deadlineInDays, days), text(.deadlineShortInDays, days))
        case -1 where !isCompleted:
            (full, short) = (text(.deadlinePassedYesterday), text(.deadlineShortPassedYesterday))
        case -1: (full, short) = (text(.deadlineYesterday), text(.yesterday))
        case ..<(-1) where !isCompleted:
            (full, short) = (text(.deadlinePassedDaysAgo, -days), text(.deadlineShortPassedDaysAgo, -days))
        default:
            let date = DueFormatting.date(deadline, today: today, calendar: calendar, locale: locale)
            full = text(.deadlineOnDate, date)
            short = DueFormatting.shortDate(deadline, today: today, calendar: calendar, locale: locale)
        }
        overdueGroupText = underOverdueHeading && tone == .passed
            ? DueFormatting.overdueGroupText(days: -days, day: deadline, calendar: calendar, locale: locale)
            : nil
        accessibilityLabel = full
        let isOmitted = omittingDay == deadline && tone != .passed
        self.text = isOmitted ? text(.deadline) : full
        shortText = !isOmitted && short.count < full.count ? short : nil
    }
}
