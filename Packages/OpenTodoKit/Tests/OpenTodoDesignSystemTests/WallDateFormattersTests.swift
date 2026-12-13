import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// The row texts' date formatters are made once and reused (WP-61, issue #32), with the
/// same texts as a formatter made for each call.
@Suite("Wall date formatters")
struct WallDateFormattersTests {
    static let berlin = Fixtures.referenceCalendar
    static let locales = ["en_GB", "en_US", "de_DE", "ja_JP"].map(Locale.init(identifier:))
    static let templates = ["jmm", "EEEE", "EEEdMMM", "EEEdMMMy", "EEE", "dMMM", "dMMMy", "LLLL", "LLLLy"]

    /// Noon UTC on 13 March 2026, a Friday.
    static let instant: Date = {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.date(from: DateComponents(year: 2026, month: 3, day: 13, hour: 12))!
    }()

    @Test("Texts match a formatter made for the call", arguments: locales)
    func sameTexts(_ locale: Locale) {
        let formatters = WallDateFormatters()
        for template in Self.templates {
            let expected = WallDateFormatters.makeDateFormatter(
                template: template, calendar: Self.berlin, locale: locale
            ).string(from: Self.instant)
            for _ in 0..<3 {
                #expect(
                    formatters.string(from: Self.instant, template: template, calendar: Self.berlin, locale: locale)
                        == expected, "\(template) in \(locale.identifier)")
            }
        }
        let end = Self.instant.addingTimeInterval(6 * 86_400)
        let interval = WallDateFormatters.makeIntervalFormatter(template: "dMMM", calendar: Self.berlin, locale: locale)
        #expect(
            formatters.string(from: Self.instant, to: end, template: "dMMM", calendar: Self.berlin, locale: locale)
                == interval.string(from: Self.instant, to: end))
    }

    @Test("A formatter is made once per template, locale and calendar")
    func reused() {
        let formatters = WallDateFormatters()
        let english = Locale(identifier: "en_GB")
        let german = Locale(identifier: "de_DE")
        // A screen of rows, each formatting its due date and weekday.
        for _ in 0..<200 {
            _ = formatters.string(from: Self.instant, template: "EEEdMMM", calendar: Self.berlin, locale: english)
            _ = formatters.string(from: Self.instant, template: "jmm", calendar: Self.berlin, locale: english)
        }
        #expect(formatters.madeCount == 2)

        #expect(
            formatters.string(from: Self.instant, template: "EEEE", calendar: Self.berlin, locale: german) == "Freitag")
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = Self.berlin.timeZone
        _ = formatters.string(from: Self.instant, template: "EEEdMMMy", calendar: buddhist, locale: english)
        #expect(formatters.madeCount == 4, "Another locale or calendar gets its own formatter")
        #expect(formatters.count == 4)
    }

    @Test("The locale's 12/24-hour format and calendar system still apply")
    func followsLocaleAndCalendar() {
        let formatters = WallDateFormatters()
        let us = formatters.string(
            from: Self.instant, template: "jmm", calendar: Self.berlin, locale: Locale(identifier: "en_US"))
        let gb = formatters.string(
            from: Self.instant, template: "jmm", calendar: Self.berlin, locale: Locale(identifier: "en_GB"))
        #expect(us.contains("12:00") && us.uppercased().contains("PM"))
        #expect(gb == "12:00")

        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = Self.berlin.timeZone
        let year = formatters.string(
            from: Self.instant, template: "y", calendar: buddhist, locale: Locale(identifier: "en_GB"))
        #expect(year.contains("2569"), "The Buddhist year of 2026: \(year)")
    }

    @Test("Past the limit the cache starts afresh instead of growing")
    func limit() {
        let formatters = WallDateFormatters(limit: 3)
        for template in Self.templates {
            _ = formatters.string(
                from: Self.instant, template: template, calendar: Self.berlin, locale: Locale(identifier: "en_GB"))
        }
        #expect(formatters.count <= 3)
        #expect(formatters.madeCount == Self.templates.count)

        formatters.removeAll()
        #expect(formatters.count == 0)
    }
}
