import Foundation
import OpenTodoModel

/// A task's time sector as the task row shows it, in the place of the due date (issue
/// #188). Pure, so it is tested on Linux.
///
/// Upstream OpenTodo v1.15.0 (unchanged up to v1.17.0) names a sector "relative to the
/// viewer's local date and first day of the week, the period's own name with its dates,
/// and 'From week 43' for a carried-over one" (web/src/lib/sectorNames.ts, `sectorLabel`,
/// `periodName`, `periodDates`; openspec/specs/time-sectors/spec.md, "Relative names and
/// carry-over"); a task without a do-on date "shows its time sector in the date slot", a
/// dated task never does (web/src/app/TaskRow.tsx). Written here from that behaviour.
///
/// - A relative word when one fits: "This week", "Next week", "This month", "Next month",
///   "This quarter", "Next quarter" (``TimeSector/relativeName(today:firstWeekday:)``).
/// - Otherwise the period's own name: "Week 47" ("Week 2, 2027" in another year), the
///   month ("January", "January 2027"), "Q2 2027".
/// - Carried over (its period ended before the current one of its kind): "From week 43",
///   or "From September" / "From Q3 2026". Upstream: such a sector "is shown quietly, never
///   in the overdue colour, and nothing is rewritten" (docs/time-sectors.md, "What a
///   sector is"). ``isCarriedOver`` is for the row's tone; it is never the overdue tint.
/// - VoiceOver: "Time sector: Next week, Week 12 (16–22 Mar)", "Time sector: Week 47 (16–22
///   Nov)", "Time sector: Week 10 (2–8 Mar), carried over".
/// - A value this client cannot read (from a newer server) has no presentation, as
///   upstream shows none.
public struct SectorPresentation: Hashable, Sendable {
    /// The SF Symbol of a sector: a calendar range, as upstream's `calendar-range` icon.
    public static let symbolName = "calendar.day.timeline.left"

    /// What the row shows: "This week", "Week 47", "From week 43".
    public var text: String
    /// What VoiceOver reads: the name, the period's dates, and "carried over".
    public var accessibilityLabel: String
    /// The sector's period ended before the current one: shown quietly (the row's
    /// secondary text, as any other sector), never in the overdue colour.
    public var isCarriedOver: Bool
    /// The relative word, when one names the sector.
    public var relativeName: TimeSector.RelativeName?
    public var symbolName: String { Self.symbolName }

    /// - Parameters:
    ///   - sector: The stored sector.
    ///   - now: The current instant.
    ///   - calendar: The viewer's calendar and time zone.
    ///   - firstWeekday: The account's first day of the week (`user_prefs.week_start`,
    ///     ``WeekStart/firstWeekday(in:)``) in `Calendar` numbering; `nil` uses
    ///     `calendar.firstWeekday`.
    ///   - locale: Language of the words and format of dates.
    /// - Returns: `nil` for a sector this client cannot read.
    public init?(
        sector: TimeSector,
        now: Date,
        calendar: Calendar,
        firstWeekday: Int? = nil,
        locale: Locale = .current
    ) {
        guard let period = sector.period else { return nil }
        let text = Localizer(locale: locale)
        let today = CalendarDay(now, in: calendar)
        let weekStart = firstWeekday ?? calendar.firstWeekday
        let own = Self.name(of: period, today: today, calendar: calendar, locale: locale)
        let dates = Self.dates(of: period, calendar: calendar, locale: locale)

        if sector.isCarriedOver(today: today, firstWeekday: weekStart) {
            isCarriedOver = true
            relativeName = nil
            self.text =
                period.kind == .week
                ? text(.sectorFromWeek, period.number) : text(.sectorFromPeriod, own)
            accessibilityLabel = text(.sectorCarriedOverAccessibility, own, dates)
            return
        }
        isCarriedOver = false
        let word = sector.relativeName(today: today, firstWeekday: weekStart)
        relativeName = word
        if let word {
            let name = text(Self.string(for: word))
            self.text = name
            accessibilityLabel = text(.sectorAccessibility, name + ", " + own, dates)
        } else {
            self.text = own
            accessibilityLabel = text(.sectorAccessibility, own, dates)
        }
    }

    /// The heading of a planned group in Upcoming: "Carried over", "This week", …,
    /// "Later" (upstream web/src/lib/sectorNames.ts, `sectorGroupName`).
    public static func groupName(_ group: SectorPlan.Group, locale: Locale = .current) -> String {
        let text = Localizer(locale: locale)
        switch group {
        case .carriedOver: return text(.sectorCarriedOver)
        case .later: return text(.sectorLater)
        default: return group.relativeName.map { text(string(for: $0)) } ?? group.rawValue
        }
    }

    static func string(for word: TimeSector.RelativeName) -> DesignString {
        switch word {
        case .thisWeek: .sectorThisWeek
        case .nextWeek: .sectorNextWeek
        case .thisMonth: .sectorThisMonth
        case .nextMonth: .sectorNextMonth
        case .thisQuarter: .sectorThisQuarter
        case .nextQuarter: .sectorNextQuarter
        }
    }

    /// A period by its own name: "Week 47", "January" (with the year outside today's),
    /// "Q2 2027" (upstream `periodName`).
    static func name(of period: TimeSector.Period, today: CalendarDay, calendar: Calendar, locale: Locale) -> String {
        let text = Localizer(locale: locale)
        let otherYear = period.year != today.year
        switch period.kind {
        case .week:
            return otherYear
                ? text(.sectorWeekOfYear, period.number, String(period.year)) : text(.sectorWeek, period.number)
        case .month:
            return WallDateFormatters.string(
                from: instant(period.firstDay), template: otherYear ? "LLLLy" : "LLLL", calendar: calendar,
                locale: locale)
        case .quarter:
            // The year as text: a number argument would be grouped ("2,027") in some locales.
            return text(.sectorQuarter, period.number, String(period.year))
        }
    }

    /// A period's days, "2–8 Nov"; a month by its first and last day, a quarter by its
    /// first and last month, "Jan – Mar" (upstream `periodDates`).
    static func dates(of period: TimeSector.Period, calendar: Calendar, locale: Locale) -> String {
        WallDateFormatters.string(
            from: instant(period.firstDay), to: instant(period.lastDay),
            template: period.kind == .quarter ? "MMM" : "dMMM", calendar: calendar, locale: locale)
    }

    private static let utc = TimeZone(identifier: "UTC") ?? .gmt

    /// Noon UTC of `day`, formatted in UTC: the day itself, whatever the viewer's zone.
    private static func instant(_ day: CalendarDay) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = utc
        let components = DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
        return gregorian.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }
}
