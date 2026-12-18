import Foundation

/// Which day it is for the account, here: the calendar and time zone, the account's day
/// start and today's day, as one value (December 2026 audit, structure recommendation 5.1).
///
/// Before this type every reader paired ``DayStart`` with its own clock and calendar, and
/// one that read "today" once and kept it stayed on yesterday (audit C-1). A reader now
/// takes a whole context from a ``DayContextSource`` and replaces it when the source sends
/// a new one, so the day start, the zone and today never come from different moments.
///
/// **The rule** is ``DayStart``'s, unchanged: an instant before the day start on the wall
/// clock belongs to the previous day, worked out on the wall clock so a daylight-saving
/// day still starts at the day start. ``day(of:)`` applies it to any instant.
///
/// **A snapshot.** ``calendar`` is pinned to the zone it had when the context was made:
/// a context made from `Calendar.autoupdatingCurrent` does not move to another zone
/// behind its reader's back. Two contexts are equal when they name the same day with the
/// same rule in the same calendar, whatever instant of that day they were made at, so a
/// source sends a new one only when something a reader shows can change.
public struct DayContext: Hashable, Sendable {
    /// The user's calendar, pinned to the time zone of the moment the context was made.
    /// Days are Gregorian whatever calendar this is (``Foundation/Calendar/storage``); keep
    /// it for formatting, the weekday and the first day of the week.
    public let calendar: Calendar
    /// The account's day start (`user_prefs.day_start`).
    public let dayStart: DayStart
    /// The account's day at the instant the context was made.
    public let today: CalendarDay

    /// The context at `instant`: today by `dayStart` in `calendar`'s zone.
    public init(at instant: Date, calendar: Calendar, dayStart: DayStart) {
        let pinned = Self.pinned(calendar)
        self.calendar = pinned
        self.dayStart = dayStart
        self.today = dayStart.day(of: instant, in: pinned)
    }

    /// The context at `instant` with the day start in minutes after midnight (0…360; other
    /// values read as midnight, see ``DayStart/init(minutes:)``).
    public init(at instant: Date, calendar: Calendar, dayStartMinutes: Int) {
        self.init(at: instant, calendar: calendar, dayStart: DayStart(minutes: dayStartMinutes))
    }

    /// The time zone the context counts days in.
    public var timeZone: TimeZone { calendar.timeZone }

    /// The account's day start in minutes after midnight (0…360).
    public var dayStartMinutes: Int { dayStart.minutes }

    /// The account's day `instant` belongs to (``DayStart/day(of:in:)``).
    public func day(of instant: Date) -> CalendarDay {
        dayStart.day(of: instant, in: calendar)
    }

    /// `instant` moved back by the day start on the wall clock: an instant whose calendar
    /// day is the account's day of `instant` (``DayStart/accountTime(_:in:)``). The list
    /// rules that only ask which calendar day "now" falls on take this in place of `now`.
    public func accountTime(_ instant: Date) -> Date {
        dayStart.accountTime(instant, in: calendar)
    }

    /// When the account's `day` begins: `day` at the day start on the wall clock.
    public func start(of day: CalendarDay) -> Date? {
        dayStart.start(of: day, in: calendar)
    }

    /// When ``today`` began.
    public var startOfToday: Date? { start(of: today) }

    /// When the account's next day begins: where a timeline needs its next entry.
    public var nextDayStart: Date? { start(of: today.adding(days: 1)) }

    /// The same calendar and day start at `instant`: today moved on (or back) to the
    /// account's day of `instant`.
    public func advanced(to instant: Date) -> DayContext {
        DayContext(at: instant, calendar: calendar, dayStart: dayStart)
    }

    /// `calendar` with its time zone, locale and week fixed, so a context made from
    /// `Calendar.autoupdatingCurrent` keeps the zone it was made in. Setting the same zone
    /// on an autoupdating calendar leaves it autoupdating, so a new calendar is built.
    private static func pinned(_ calendar: Calendar) -> Calendar {
        var pinned = Calendar(identifier: calendar.identifier)
        pinned.locale = calendar.locale
        pinned.timeZone = TimeZone(identifier: calendar.timeZone.identifier) ?? calendar.timeZone
        pinned.firstWeekday = calendar.firstWeekday
        pinned.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
        return pinned
    }
}

/// Where a reader gets its ``DayContext``: the current one, and a new one whenever the day,
/// the day start or the time zone may have changed.
///
/// It reads the clock, the calendar and the day start anew for every context, so it never
/// keeps an old answer itself; ``updates()`` sends the current context at once and again
/// after every signal of `changes` or of the calendar provider, without repeats. The
/// repository's lists build one on ``Repository/dayChanges()`` (`Repository.dayContexts`),
/// so a model's today moves on at the day start even when none of its rows change.
public struct DayContextSource: Sendable {
    /// The clock the contexts are made at.
    public let now: @Sendable () -> Date
    private let calendars: CalendarProvider
    private let dayStartMinutes: @Sendable () -> Int
    private let changes: @Sendable () -> AsyncStream<Void>

    /// - Parameters:
    ///   - calendars: the user's calendar, read for every context; its ``CalendarProvider/changes``
    ///     are followed by ``updates()``.
    ///   - now: the clock.
    ///   - dayStartMinutes: the account's day start in minutes after midnight, read for every
    ///     context.
    ///   - changes: yields when the day or the day start may have changed (the repository's
    ///     ``Repository/dayChanges()``); each call returns a new stream.
    public init(
        calendars: CalendarProvider = .system,
        now: @escaping @Sendable () -> Date = { Date() },
        dayStartMinutes: @escaping @Sendable () -> Int = { 0 },
        changes: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
    ) {
        self.calendars = calendars
        self.now = now
        self.dayStartMinutes = dayStartMinutes
        self.changes = changes
    }

    /// The context at `instant`, with the calendar and the day start of the moment.
    public func context(at instant: Date) -> DayContext {
        DayContext(at: instant, calendar: calendars.current, dayStartMinutes: dayStartMinutes())
    }

    /// The context now.
    public var current: DayContext { context(at: now()) }

    /// The current context right away, then a new one after every signal that changed it
    /// (the day, the day start or the calendar), without repeats. Subscribes to the signals
    /// before it reads the first context, so a change in between is not lost. Ends when
    /// both signals have ended (a source that never changes). Cancel the iterating task to
    /// stop.
    public func updates() -> AsyncStream<DayContext> {
        let (stream, continuation) = AsyncStream.makeStream(of: DayContext.self, bufferingPolicy: .bufferingNewest(1))
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let (dayChanges, zoneChanges) = (changes(), calendars.changes())
        let first = current
        continuation.yield(first)
        let task = Task { [self] in
            async let forwarding: Void = Self.forward(dayChanges, zoneChanges, to: signal)
            var last = first
            for await _ in signals {
                let next = current
                guard next != last else { continue }
                last = next
                continuation.yield(next)
            }
            await forwarding
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Yields to `signal` for every element of `first` and `second`; finishes it once both
    /// have ended.
    private static func forward(
        _ first: AsyncStream<Void>, _ second: AsyncStream<Void>, to signal: AsyncStream<Void>.Continuation
    ) async {
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await _ in first { signal.yield() }
            }
            group.addTask {
                for await _ in second { signal.yield() }
            }
        }
        signal.finish()
    }

    /// Always `calendar` and `dayStartMinutes`, on the clock `now` (tests and previews).
    public static func fixed(_ calendar: Calendar, dayStartMinutes: Int = 0, now: @escaping @Sendable () -> Date)
        -> DayContextSource
    {
        DayContextSource(calendars: .fixed(calendar), now: now, dayStartMinutes: { dayStartMinutes })
    }
}
