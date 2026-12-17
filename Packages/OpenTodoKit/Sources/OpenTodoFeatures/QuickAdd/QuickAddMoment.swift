import Foundation
import OpenTodoModel

/// The moment Quick Add reads a line at: the same for the device's parser
/// (``LocalQuickAddParser``) and the server's (``ServerQuickAddParser``), so the date chip
/// the device shows first does not move when the server's answer arrives (finding D-1).
///
/// "Today" is the account's day (``DayStart/day(of:in:)``): with a 04:00 day start, at
/// 01:30 on Thursday it is still Wednesday. The wall time is the device's clock.
public struct QuickAddMoment: Hashable, Sendable {
    /// The instant the line is read at.
    public var now: Date
    /// The Gregorian calendar in the device's zone (``Foundation/Calendar/storage``): due
    /// dates are stored Gregorian whatever calendar the device shows.
    public var calendar: Calendar
    /// The account's day start.
    public var dayStart: DayStart
    /// The account's day at ``now``.
    public var today: CalendarDay
    /// The device's wall-clock time at ``now``.
    public var wallTime: WallTime

    /// `true` between midnight and the day start, while ``today`` is the calendar day
    /// before the one the clock shows.
    public var isBeforeDayStart: Bool { today != CalendarDay(now, in: calendar) }
}

extension DayContext {
    /// The moment Quick Add reads a line at `instant` in this context's zone: the account's
    /// day of `instant` after the day start, and the wall time. Both parsers take it from
    /// the same ``DayContextSource``, so they never disagree about today.
    public func quickAddMoment(at instant: Date) -> QuickAddMoment {
        let storage = calendar.storage
        let clock = storage.dateComponents([.hour, .minute], from: instant)
        return QuickAddMoment(
            now: instant, calendar: storage, dayStart: dayStart, today: day(of: instant),
            wallTime: WallTime(hour: clock.hour ?? 0, minute: clock.minute ?? 0))
    }
}

extension DayContextSource {
    /// The moment Quick Add reads a line at now (``DayContext/quickAddMoment(at:)``): the
    /// clock is read once, for the day and the wall time alike.
    public func quickAddMoment() -> QuickAddMoment {
        let instant = now()
        return context(at: instant).quickAddMoment(at: instant)
    }
}

extension DayStart {
    /// The moment Quick Add reads a line at `instant` in `calendar`'s zone: the account's
    /// today after this day start, and the wall time. Of `calendar` only the zone counts.
    public func quickAddMoment(at instant: Date, in calendar: Calendar) -> QuickAddMoment {
        DayContext(at: instant, calendar: calendar, dayStart: self).quickAddMoment(at: instant)
    }
}
