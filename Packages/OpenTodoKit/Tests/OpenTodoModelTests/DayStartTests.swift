import Foundation
import Testing
@testable import OpenTodoModel

/// The account's day start (`user_prefs.day_start`, issue #218): one rule for every
/// "today", on the wall clock, so daylight-saving days start at the day start too.
@Suite("Day start")
struct DayStartTests {
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    let berlin = Self.calendar("Europe/Berlin")
    let newYork = Self.calendar("America/New_York")
    let dayStart = DayStart(minutes: 270)

    /// `hour`:`minute` wall time on the given day in `calendar`'s zone (the first
    /// occurrence of a repeated time).
    func time(
        _ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func berlinMarch(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        time(berlin, 2026, 3, day, hour, minute)
    }

    func march(_ day: Int) -> CalendarDay { CalendarDay(year: 2026, month: 3, day: day) }

    @Test("With 04:30, a time before 04:30 belongs to the previous day")
    func beforeAndAfter() {
        #expect(dayStart.day(of: berlinMarch(12, 2), in: berlin) == march(11))
        #expect(dayStart.day(of: berlinMarch(12, 4, 29), in: berlin) == march(11))
        #expect(dayStart.day(of: berlinMarch(12, 4, 30), in: berlin) == march(12))
        #expect(dayStart.day(of: berlinMarch(12, 23, 59), in: berlin) == march(12))
        #expect(dayStart.day(of: berlinMarch(12, 0), in: berlin) == march(11))
        // Midnight is the calendar day.
        #expect(DayStart.midnight.day(of: berlinMarch(12, 2), in: berlin) == march(12))
        #expect(dayStart.start(of: march(12), in: berlin) == berlinMarch(12, 4, 30))
    }

    @Test("A value outside 00:00…06:00 reads as midnight, as upstream reads it")
    func outOfRange() {
        #expect(DayStart(minutes: 361) == .midnight)
        #expect(DayStart(minutes: -1) == .midnight)
        #expect(DayStart(minutes: 360).minutes == 360)
        #expect(DayStart(minutes: 270).wallTime == WallTime(hour: 4, minute: 30))
    }

    @Test("Now moved back by the day start: 02:00 is 21:30 the evening before; 09:00 is 04:30")
    func accountTime() {
        #expect(dayStart.accountTime(berlinMarch(12, 2), in: berlin) == berlinMarch(11, 21, 30))
        #expect(dayStart.accountTime(berlinMarch(12, 9), in: berlin) == berlinMarch(12, 4, 30))
        let withSeconds = berlinMarch(12, 2).addingTimeInterval(42.5)
        #expect(dayStart.accountTime(withSeconds, in: berlin) == berlinMarch(11, 21, 30).addingTimeInterval(42.5))
        #expect(DayStart.midnight.accountTime(berlinMarch(12, 2), in: berlin) == berlinMarch(12, 2))
    }

    @Test("Spring forward in Berlin (29 March 2026): the day starts at 04:30 summer time, 23 hours after the last")
    func springForward() {
        // 04:30 CEST is 02:30 UTC; 4 h 30 min after midnight would be 05:30 CEST.
        let start = berlinMarch(29, 4, 30)
        #expect(dayStart.start(of: march(29), in: berlin) == start)
        #expect(start == Date(timeIntervalSince1970: 1_774_751_400))
        #expect(dayStart.day(of: berlinMarch(29, 4, 29), in: berlin) == march(28))
        #expect(dayStart.day(of: start, in: berlin) == march(29))
        #expect(dayStart.day(of: berlinMarch(29, 5), in: berlin) == march(29), "Seconds math says the 28th here")
        #expect(dayStart.day(of: berlinMarch(29, 3), in: berlin) == march(28))

        let day = dayStart.interval(containing: berlinMarch(29, 2, 30), in: berlin)
        #expect(day.lowerBound == berlinMarch(28, 4, 30))
        #expect(day.upperBound == start)
        #expect(day.upperBound.timeIntervalSince(day.lowerBound) == 23 * 3_600)

        // Moved back, 05:00 CEST is still on the 29th.
        let moved = dayStart.accountTime(berlinMarch(29, 5), in: berlin)
        #expect(CalendarDay(moved, in: berlin) == march(29))
        #expect(moved == berlinMarch(29, 0, 30))
    }

    @Test("Fall back in Berlin (25 October 2026): the day before is 25 hours long")
    func fallBack() {
        let october = { (day: Int, hour: Int, minute: Int) in self.time(self.berlin, 2026, 10, day, hour, minute) }
        let start = october(25, 4, 30)
        #expect(dayStart.start(of: CalendarDay(year: 2026, month: 10, day: 25), in: berlin) == start)
        let day = dayStart.interval(containing: october(25, 3, 0), in: berlin)
        #expect(day.upperBound == start)
        #expect(day.upperBound.timeIntervalSince(day.lowerBound) == 25 * 3_600)
        #expect(dayStart.day(of: october(25, 4, 29), in: berlin) == CalendarDay(year: 2026, month: 10, day: 24))
        #expect(dayStart.day(of: start, in: berlin) == CalendarDay(year: 2026, month: 10, day: 25))
    }

    @Test("A day start in a spring-forward gap starts the day when the gap ends")
    func dayStartInGap() {
        // New York, 14 March 2027: 02:00 EST jumps to 03:00 EDT, so 02:30 never happens.
        let rule = DayStart(minutes: 150)
        let day = CalendarDay(year: 2027, month: 3, day: 14)
        let gapEnd = Date(timeIntervalSince1970: 1_805_007_600)  // 03:00 EDT = 07:00 UTC
        #expect(rule.start(of: day, in: newYork) == gapEnd)
        #expect(rule.day(of: gapEnd.addingTimeInterval(-1), in: newYork) == day.adding(days: -1))
        #expect(rule.day(of: gapEnd, in: newYork) == day)
    }

    @Test("A day start in an autumn overlap starts the day at its first occurrence; the day never turns back")
    func dayStartInOverlap() {
        // New York, 7 November 2027: 02:00 EDT goes back to 01:00 EST, so 01:30 happens twice.
        let rule = DayStart(minutes: 90)
        let day = CalendarDay(year: 2027, month: 11, day: 7)
        let first = Date(timeIntervalSince1970: 1_825_565_400)  // 01:30 EDT = 05:30 UTC
        #expect(rule.start(of: day, in: newYork) == first)
        #expect(rule.day(of: first.addingTimeInterval(-1), in: newYork) == day.adding(days: -1))
        #expect(rule.day(of: first, in: newYork) == day)
        // 01:00 EST, the second time the clock reads 01:00: the day has begun already.
        let repeated = first.addingTimeInterval(30 * 60)
        #expect(newYork.component(.hour, from: repeated) == 1)
        #expect(rule.day(of: repeated, in: newYork) == day)
    }

    @Test("Every hour across both changes: the day is the wall clock's, and accountTime lands on it")
    func sweep() {
        for (month, day) in [(3, 27), (10, 23)] {
            let start = time(berlin, 2026, month, day, 0)
            for step in 0..<(4 * 24 * 4) {
                let instant = start.addingTimeInterval(TimeInterval(step) * 15 * 60)
                let parts = berlin.dateComponents([.hour, .minute], from: instant)
                let calendarDay = CalendarDay(instant, in: berlin)
                let expected = parts.hour! * 60 + parts.minute! < 270 ? calendarDay.adding(days: -1) : calendarDay
                #expect(dayStart.day(of: instant, in: berlin) == expected, "\(instant)")
                #expect(CalendarDay(dayStart.accountTime(instant, in: berlin), in: berlin) == expected, "\(instant)")
                #expect(dayStart.interval(containing: instant, in: berlin).contains(instant), "\(instant)")
            }
        }
    }
}
