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

extension DayStart {
    /// The moment Quick Add reads a line at `instant` in `calendar`'s zone: the account's
    /// today after this day start, and the wall time. Of `calendar` only the zone counts.
    public func quickAddMoment(at instant: Date, in calendar: Calendar) -> QuickAddMoment {
        let storage = calendar.storage
        let clock = storage.dateComponents([.hour, .minute], from: instant)
        return QuickAddMoment(
            now: instant, calendar: storage, dayStart: self, today: day(of: instant, in: storage),
            wallTime: WallTime(hour: clock.hour ?? 0, minute: clock.minute ?? 0))
    }
}
