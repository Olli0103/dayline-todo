import Foundation
import Synchronization

/// The date formatters of the row texts (``DueFormatting``, ``SectorPresentation``), made
/// once per template, locale and calendar and then reused (WP-61, issue #32).
///
/// Every task row on screen formats its due date, deadline and sector in its `body`, and
/// again every minute (`TimelineView(.everyMinute)` in the lists). A `DateFormatter` with
/// a localized template is costly to make: ICU loads the locale's patterns and resolves
/// the template each time. Made per call, that was several formatters per row per update
/// on the main thread, while scrolling a long list.
///
/// - The formatters format wall values (``CalendarDay``, ``WallTime``) as UTC instants,
///   in the viewer's calendar system, as before.
/// - A formatter is never changed after it is made, and formatting happens under the
///   lock, so the views and the Watch snapshot can format from any thread.
/// - When the user changes the language, region or 12/24-hour setting, the shared cache
///   is emptied, so the next text follows the new setting as it did before.
/// - More than ``limit`` formatters (a screen needs a few templates in one locale and
///   calendar) empty the cache rather than grow it.
final class WallDateFormatters: Sendable {
    /// The app's formatters.
    static let shared: WallDateFormatters = {
        let shared = WallDateFormatters()
        #if canImport(Darwin)
        // The system's locale settings changed: formatters made for the old ones must go.
        _ = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil
        ) { _ in
            shared.removeAll()
        }
        #endif
        return shared
    }()

    /// How many formatters are kept at most.
    let limit: Int

    init(limit: Int = 64) {
        self.limit = limit
    }

    /// "Fri 13 Mar" for `instant` (a UTC instant of a wall value), from `template`.
    static func string(from instant: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        shared.string(from: instant, template: template, calendar: calendar, locale: locale)
    }

    /// "2–8 Nov" from `start` to `end` (UTC instants of wall days), from `template`.
    static func string(
        from start: Date, to end: Date, template: String, calendar: Calendar, locale: Locale
    ) -> String {
        shared.string(from: start, to: end, template: template, calendar: calendar, locale: locale)
    }

    /// See ``string(from:template:calendar:locale:)``.
    func string(from instant: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let key = Key(kind: .date, template: template, locale: locale, calendar: calendar)
        return state.withLock { state in
            let formatter: DateFormatter
            if let cached = state.formatters[key] as? DateFormatter {
                formatter = cached
            } else {
                formatter = Self.makeDateFormatter(template: template, calendar: calendar, locale: locale)
                state.insert(formatter, for: key, limit: limit)
            }
            return formatter.string(from: instant)
        }
    }

    /// See ``string(from:to:template:calendar:locale:)``.
    func string(from start: Date, to end: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let key = Key(kind: .interval, template: template, locale: locale, calendar: calendar)
        return state.withLock { state in
            let formatter: DateIntervalFormatter
            if let cached = state.formatters[key] as? DateIntervalFormatter {
                formatter = cached
            } else {
                formatter = Self.makeIntervalFormatter(template: template, calendar: calendar, locale: locale)
                state.insert(formatter, for: key, limit: limit)
            }
            return formatter.string(from: start, to: end)
        }
    }

    /// How many formatters are kept.
    var count: Int {
        state.withLock { $0.formatters.count }
    }

    /// How many formatters were made so far.
    var madeCount: Int {
        state.withLock { $0.made }
    }

    /// Forgets every formatter.
    func removeAll() {
        state.withLock { $0.formatters.removeAll() }
    }

    // MARK: - Private

    private enum Kind: Hashable {
        case date, interval
    }

    private struct Key: Hashable {
        let kind: Kind
        let template: String
        let locale: Locale
        let calendar: Calendar
    }

    private struct State {
        var formatters: [Key: Formatter] = [:]
        var made = 0

        mutating func insert(_ formatter: Formatter, for key: Key, limit: Int) {
            if formatters.count >= limit { formatters.removeAll() }
            formatters[key] = formatter
            made += 1
        }
    }

    private let state = Mutex(State())

    private static let utc = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current

    /// The viewer's calendar system, in UTC (``CalendarDay`` and ``WallTime`` are wall
    /// values: no daylight-saving gap may shift them).
    private static func display(_ calendar: Calendar) -> Calendar {
        var display = calendar
        display.timeZone = utc
        return display
    }

    static func makeDateFormatter(template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        // Locale first: setting it resets the formatter's calendar.
        formatter.locale = locale
        formatter.calendar = display(calendar)
        formatter.timeZone = utc
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    static func makeIntervalFormatter(template: String, calendar: Calendar, locale: Locale) -> DateIntervalFormatter {
        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.calendar = display(calendar)
        formatter.timeZone = utc
        formatter.dateTemplate = template
        return formatter
    }
}
