import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// Due texts against the fixed reference date: Wednesday 11 March 2026, 11:00 in
/// Berlin. English tests use en_GB so times are 24-hour like German.
@Suite("DuePresentation")
struct DuePresentationTests {
    static let now = Fixtures.referenceDate
    static let berlin = Fixtures.referenceCalendar
    static let today = CalendarDay(now, in: berlin)
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")
    static let tokyoZone = TimeZone(identifier: "Asia/Tokyo")!

    static func text(
        _ due: Due,
        _ locale: Locale = english,
        calendar: Calendar = berlin,
        completed: Bool = false
    ) -> DuePresentation {
        DuePresentation(due: due, now: now, calendar: calendar, locale: locale, isCompleted: completed)
    }

    @Test("Today: all-day and timed")
    func today() {
        #expect(Self.text(.allDay(Self.today)).text == "Today")
        #expect(Self.text(.allDay(Self.today), Self.german).text == "Heute")
        #expect(Self.text(.floating(Self.today, hour: 18)).text == "Today, 18:00")
        #expect(Self.text(.floating(Self.today, hour: 18), Self.german).text == "Heute, 18:00")
        // A time earlier today is still Today, not overdue (server-contract.md).
        let earlier = Self.text(.floating(Self.today, hour: 8))
        #expect(earlier.text == "Today, 08:00")
        #expect(!earlier.isOverdue)
        #expect(earlier.bucket == .today)
    }

    @Test("Tomorrow and later")
    func upcoming() {
        #expect(Self.text(.allDay(Self.today.adding(days: 1))).text == "Tomorrow")
        #expect(Self.text(.floating(Self.today.adding(days: 1), hour: 9, minute: 30), Self.german).text
            == "Morgen, 09:30")
        // Within the coming week: the weekday. 14 March 2026 is a Saturday.
        #expect(Self.text(.allDay(Self.today.adding(days: 3))).text == "Saturday")
        #expect(Self.text(.allDay(Self.today.adding(days: 3)), Self.german).text == "Samstag")
        #expect(Self.text(.floating(Self.today.adding(days: 3), hour: 7)).text == "Saturday, 07:00")
        // Further away: a short date, with the year only when it differs.
        let later = Self.text(.allDay(Self.today.adding(days: 40))).text  // Mon 20 Apr 2026
        #expect(later.contains("20") && later.contains("Apr") && !later.contains("2026"))
        let nextYear = Self.text(.allDay(Self.today.adding(days: 300))).text  // 5 Jan 2027
        #expect(nextYear.contains("2027"))
    }

    @Test("Overdue is said in words")
    func overdue() {
        let yesterday = Self.text(.allDay(Self.today.adding(days: -1)))
        #expect(yesterday.text == "Overdue since yesterday")
        #expect(yesterday.isOverdue)
        #expect(yesterday.bucket == .overdue)
        #expect(Self.text(.allDay(Self.today.adding(days: -1)), Self.german).text == "Seit gestern überfällig")
        #expect(Self.text(.floating(Self.today.adding(days: -3), hour: 9)).text == "Overdue for 3 days")
        #expect(Self.text(.allDay(Self.today.adding(days: -3)), Self.german).text == "Seit 3 Tagen überfällig")
        // The symbol differs too, so the state is not carried by colour alone.
        #expect(yesterday.symbolName != Self.text(.allDay(Self.today)).symbolName)
    }

    @Test("The Overdue group shortens only the visible due text")
    func overdueGroup() {
        let due = Due.allDay(Self.today.adding(days: -3))
        for (locale, short, spoken) in [
            (Self.english, "3 days ago", "Overdue for 3 days"),
            (Self.german, "vor 3 Tagen", "Seit 3 Tagen überfällig"),
        ] {
            let grouped = DuePresentation(
                due: due, now: Self.now, calendar: Self.berlin, locale: locale, underOverdueHeading: true)
            #expect(grouped.displayText == short)
            #expect(grouped.shortDisplayText == nil)
            #expect(grouped.accessibilityLabel == spoken)
            #expect(Self.text(due, locale).displayText == spoken)
        }
        let older = DuePresentation(
            due: .allDay(Self.today.adding(days: -5)), now: Self.now, calendar: Self.berlin,
            locale: Self.english, underOverdueHeading: true)
        #expect(older.displayText == "Since Fri")
        #expect(older.accessibilityLabel == "Overdue for 5 days")
    }

    @Test("Completed tasks are never overdue")
    func completedNotOverdue() {
        let done = Self.text(.allDay(Self.today.adding(days: -1)), completed: true)
        #expect(!done.isOverdue)
        #expect(done.text == "Yesterday")
        #expect(Self.text(.floating(Self.today.adding(days: -1), hour: 17), Self.german, completed: true).text
            == "Gestern, 17:00")
        let older = Self.text(.allDay(Self.today.adding(days: -5)), completed: true).text
        #expect(older.contains("6") && older.contains("Mar"))
    }

    @Test("A due in another time zone shows local time and the original")
    func otherTimeZone() {
        // Tomorrow 06:00 in Tokyo is today 22:00 in Berlin.
        let due = Due.zoned(Self.today.adding(days: 1), hour: 6, timeZone: Self.tokyoZone)
        let inBerlin = Self.text(due)
        #expect(inBerlin.text == "Today, 22:00")
        #expect(inBerlin.timeZoneHint == "06:00 in Tokyo")
        #expect(inBerlin.displayText == "Today, 22:00 · 06:00 in Tokyo")
        #expect(inBerlin.accessibilityLabel == "Due: Today, 22:00, 06:00 in Tokyo")

        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = Self.tokyoZone
        let inTokyo = Self.text(due, calendar: tokyo)
        #expect(inTokyo.text == "Tomorrow, 06:00")
        #expect(inTokyo.timeZoneHint == nil)
    }

    @Test("Floating times are never converted")
    func floatingNotConverted() {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = Self.tokyoZone
        let due = Due.floating(CalendarDay(Self.now, in: tokyo), hour: 18)
        let presentation = Self.text(due, calendar: tokyo)
        #expect(presentation.text == "Today, 18:00")
        #expect(presentation.timeZoneHint == nil)
    }

    @Test("An unknown zone still names the zone")
    func unknownZone() {
        let due = Due(date: Self.today, time: WallTime(hour: 9), timeZoneIdentifier: "Mars/Olympus_Mons")
        #expect(Self.text(due).timeZoneHint == "09:00 in Olympus Mons")
    }

    @Test("12-hour locales get a 12-hour time")
    func twelveHourClock() {
        let text = Self.text(.floating(Self.today, hour: 18), Locale(identifier: "en_US")).text
        #expect(text.hasPrefix("Today, 6:00"))
        #expect(text.hasSuffix("PM"))
    }

    @Test("VoiceOver: overdue as is, otherwise prefixed with Due")
    func accessibility() {
        #expect(Self.text(.allDay(Self.today.adding(days: -1))).accessibilityLabel == "Overdue since yesterday")
        #expect(Self.text(.floating(Self.today, hour: 18)).accessibilityLabel == "Due: Today, 18:00")
        #expect(Self.text(.allDay(Self.today), Self.german).accessibilityLabel == "Fällig: Heute")
    }

    @Test("Place names are the system's localized city names")
    func placeNames() {
        func place(_ zone: String, _ locale: Locale = Self.english) -> String {
            DueFormatting.place(ofZone: zone, locale: locale, at: Self.now)
        }
        #expect(place("Asia/Tokyo") == "Tokyo")
        #expect(place("Asia/Tokyo", Self.german) == "Tokio")
        #expect(place("America/Argentina/Buenos_Aires") == "Buenos Aires")
        #expect(place("Asia/Ho_Chi_Minh", Self.german) == "Ho-Chi-Minh-Stadt")
        // An alias identifier gets the current name (and does not crash on Linux).
        #expect(place("Europe/Kiev") == "Kyiv")
        #expect(place("Europe/Kiev", Self.german) == "Kiew")
        // Zones without a city.
        #expect(place("UTC") == "UTC")
        #expect(place("Etc/GMT+5") == "GMT-5")
    }

    @Test("German names the city in German")
    func germanCity() {
        let due = Due.zoned(Self.today.adding(days: 1), hour: 6, timeZone: Self.tokyoZone)
        let inBerlin = Self.text(due, Self.german)
        #expect(inBerlin.timeZoneHint == "06:00 in Tokio")
        #expect(inBerlin.displayText == "Heute, 22:00 · 06:00 in Tokio")
    }

    @Test("A list that names the day leaves the day out")
    func omittingDay() {
        func text(_ due: Due, completed: Bool = false, on day: CalendarDay = Self.today) -> DuePresentation {
            DuePresentation(
                due: due, now: Self.now, calendar: Self.berlin, locale: Self.english, isCompleted: completed,
                omittingDay: day)
        }
        // Timed: only the time.
        let timed = text(.floating(Self.today, hour: 18))
        #expect(timed.text == "18:00")
        #expect(timed.accessibilityLabel == "Due: 18:00")
        #expect(!timed.isImpliedByContext)
        // All-day on that day: implied, the row shows no date.
        #expect(text(.allDay(Self.today)).isImpliedByContext)
        #expect(text(.allDay(Self.today), completed: true).isImpliedByContext)
        // A zoned due keeps its hint.
        let tokyo = text(.zoned(Self.today.adding(days: 1), hour: 6, timeZone: Self.tokyoZone))
        #expect(tokyo.displayText == "22:00 · 06:00 in Tokyo")
        // Overdue is still said in words, even under its own day.
        let yesterday = Self.today.adding(days: -1)
        let overdue = text(.allDay(yesterday), on: yesterday)
        #expect(overdue.text == "Overdue since yesterday")
        #expect(!overdue.isImpliedByContext)
        // Another day than the list's: the full text.
        #expect(text(.allDay(Self.today.adding(days: 1))).text == "Tomorrow")
        // Upcoming day heading: tomorrow's time only.
        let upcoming = text(.floating(Self.today.adding(days: 1), hour: 9, minute: 30), on: Self.today.adding(days: 1))
        #expect(upcoming.text == "09:30")
    }
}
