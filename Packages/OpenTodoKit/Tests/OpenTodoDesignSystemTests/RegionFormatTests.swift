import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// Dates and times follow the region and the 12/24-hour setting, the words follow the
/// language (issue #413): German and English, each with a 12-hour and a 24-hour clock,
/// and English with a German region, as the owner uses.
@Suite("Region and clock formats")
struct RegionFormatTests {
    static let now = Fixtures.referenceDate
    static let berlin = Fixtures.referenceCalendar
    static let today = CalendarDay(now, in: berlin)

    static func due(_ due: Due, _ locale: String) -> String {
        DuePresentation(due: due, now: now, calendar: berlin, locale: Locale(identifier: locale)).text
    }

    @Test("English with a German region: English words, 24-hour time, day before month")
    func englishInGermany() {
        #expect(Self.due(.floating(Self.today, hour: 18), "en_DE") == "Today, 18:00")
        #expect(Self.due(.allDay(Self.today.adding(days: 1)), "en_DE") == "Tomorrow")
        let later = Self.due(.allDay(Self.today.adding(days: 40)), "en_DE")  // Mon 20 Apr 2026
        guard let day = later.range(of: "20"), let month = later.range(of: "Apr") else {
            Issue.record("No day or month in \(later)")
            return
        }
        #expect(day.lowerBound < month.lowerBound, "\(later)")
    }

    @Test(
        "The 12-hour and 24-hour settings apply in both languages",
        arguments: [
            ("de_DE", "Heute, 18:00"), ("en_GB", "Today, 18:00"), ("en_US@hours=h23", "Today, 18:00"),
            ("de_DE@hours=h23", "Heute, 18:00"),
        ])
    func twentyFourHours(locale: String, expected: String) {
        #expect(Self.due(.floating(Self.today, hour: 18), locale) == expected)
    }

    @Test("A 12-hour clock in German and English", arguments: ["de_DE@hours=h12", "en_US", "en_DE@hours=h12"])
    func twelveHours(locale: String) {
        let text = Self.due(.floating(Self.today, hour: 18), locale)
        #expect(text.contains("6:00"), "\(locale): \(text)")
        #expect(!text.contains("18"), "\(locale): \(text)")
        #expect(text.hasPrefix(locale.hasPrefix("de") ? "Heute" : "Today"), "\(locale): \(text)")
    }

    // MARK: The date under a large title (issue #409)

    static func header(_ date: Date, _ style: Date.FormatStyle, _ locale: String) -> String {
        var style = style.locale(Locale(identifier: locale))
        style.timeZone = berlin.timeZone
        style.calendar = berlin
        return date.formatted(style)
    }

    /// The words and numbers of `text` in order, without punctuation.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Saturday 12 December 2026, noon in Berlin: the day of the report.
    static let december12 = berlin.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12)) ?? now

    @Test("The header date in full and abbreviated, in German, English and English with a German region")
    func headerDate() {
        #expect(Self.header(Self.december12, HeaderDateFormat.full, "de_DE") == "Samstag, 12. Dezember")
        #expect(Self.header(Self.december12, HeaderDateFormat.full, "en_US") == "Saturday, December 12")
        #expect(Self.header(Self.december12, HeaderDateFormat.abbreviated, "en_US") == "Sat, Dec 12")
        // The punctuation between the short words differs between versions of the locale
        // data ("Sa., 12. Dez." or "Sa. 12. Dez."), so these compare the words in order.
        #expect(Self.words(Self.header(Self.december12, HeaderDateFormat.abbreviated, "de_DE")) == ["Sa", "12", "Dez"])
        #expect(Self.words(Self.header(Self.december12, HeaderDateFormat.abbreviated, "en_DE")) == ["Sat", "12", "Dec"])
        #expect(HeaderDateFormat.style(isAccessibilitySize: true) == HeaderDateFormat.abbreviated)
        #expect(HeaderDateFormat.style(isAccessibilitySize: false) == HeaderDateFormat.full)
    }

    @Test(
        "On every day of the year the abbreviated header date is short enough for the largest text size",
        arguments: ["de_DE", "en_US", "en_DE", "en_GB"])
    func abbreviatedFits(locale: String) {
        // "Mittwoch, 11. März" (18 characters) fits the iPhone's subtitle at the largest
        // text size; "Samstag, 12. Dezember" (21) did not (issue #409).
        var longestFull = 0
        for offset in 0..<365 {
            guard let date = Self.berlin.date(byAdding: .day, value: offset, to: Self.december12) else { continue }
            let abbreviated = Self.header(date, HeaderDateFormat.abbreviated, locale)
            #expect(abbreviated.count <= 15, "\(locale): \(abbreviated)")
            longestFull = max(longestFull, Self.header(date, HeaderDateFormat.full, locale).count)
        }
        #expect(longestFull >= 21, "\(locale): the full date is the long one")
    }
}
