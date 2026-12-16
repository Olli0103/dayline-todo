import Foundation

extension Calendar {
    /// The calendar stored days are read and written with: Gregorian, in this calendar's
    /// time zone.
    ///
    /// The server's dates are ISO 8601 (`"YYYY-MM-DD"`), whatever calendar the user's device
    /// shows. 16 December 2026 is 2569-12-16 in the Buddhist calendar, so year, month and
    /// day of a stored date must never come from the user's own calendar, in either
    /// direction. ``CalendarDay/init(_:in:)``, ``CalendarDay/instant(at:in:)``,
    /// ``Due/local(in:)`` and ``DayStart`` use it, so callers may pass any calendar. Keep
    /// the user's calendar for formatting, the weekday and the first day of the week.
    public var storage: Calendar {
        switch identifier {
        case .gregorian, .iso8601:
            return self
        default:
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = timeZone
            return gregorian
        }
    }
}

/// The user's calendar and time zone as they are now, and a signal when they change.
///
/// A stored `Calendar.current` keeps the time zone of the moment it was read, so after
/// travel Today, snoozes and reminder times would follow the old zone until the app is
/// launched again. Whatever lives longer than one calculation keeps a provider instead,
/// reads ``current`` for each calculation, and starts over on ``changes``.
public struct CalendarProvider: Sendable {
    private let read: @Sendable () -> Calendar
    /// A new stream that yields once per change until it is cancelled.
    public let changes: @Sendable () -> AsyncStream<Void>

    /// - Parameters:
    ///   - changes: Yields after `current` began to answer differently.
    ///   - current: Reads the calendar; called for every calculation.
    public init(
        changes: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
        current: @escaping @Sendable () -> Calendar
    ) {
        self.changes = changes
        self.read = current
    }

    /// The calendar now. Read it once per calculation, so that one result never mixes two
    /// time zones.
    public var current: Calendar { read() }

    /// The device's calendar and time zone. Signals `NSSystemTimeZoneDidChange`.
    public static let system = CalendarProvider(changes: systemTimeZoneChanges) { Calendar.current }

    /// Always `calendar` (tests and previews).
    public static func fixed(_ calendar: Calendar) -> CalendarProvider {
        CalendarProvider { calendar }
    }

    private static let systemTimeZoneChanges: @Sendable () -> AsyncStream<Void> = {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let observer = Observer(
            NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil) { _ in
                continuation.yield()
            })
        continuation.onTermination = { _ in NotificationCenter.default.removeObserver(observer.token) }
        return stream
    }

    /// The notification centre's token, which is only handed back to it.
    private struct Observer: @unchecked Sendable {
        let token: any NSObjectProtocol
        init(_ token: any NSObjectProtocol) { self.token = token }
    }
}
