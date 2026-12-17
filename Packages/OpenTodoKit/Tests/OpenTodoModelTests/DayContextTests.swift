import Foundation
import Synchronization
import Testing
@testable import OpenTodoModel

/// One value for "which day it is for the account, here" (audit e8a3454, structure
/// recommendation 5.1): the calendar, the time zone, the day start and today, by the rule
/// of ``DayStart``.
@Suite("Day context")
struct DayContextTests {
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    let berlin = Self.calendar("Europe/Berlin")
    let newYork = Self.calendar("America/New_York")
    let auckland = Self.calendar("Pacific/Auckland")

    /// `hour`:`minute` wall time on the given day in `calendar`'s zone (the first occurrence
    /// of a repeated time).
    func time(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func berlinMarch(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        time(berlin, 2026, 3, day, hour, minute)
    }

    func march(_ day: Int) -> CalendarDay { CalendarDay(year: 2026, month: 3, day: day) }

    // MARK: - The day start

    @Test("With 04:30, today before the day start is the previous day; from 04:30 on it is the calendar day")
    func beforeAndAfterDayStart() {
        let before = DayContext(at: berlinMarch(12, 2), calendar: berlin, dayStartMinutes: 270)
        #expect(before.today == march(11))
        #expect(before.startOfToday == berlinMarch(11, 4, 30))
        #expect(before.nextDayStart == berlinMarch(12, 4, 30))
        #expect(before.accountTime(berlinMarch(12, 2)) == berlinMarch(11, 21, 30))

        let justBefore = DayContext(at: berlinMarch(12, 4, 29), calendar: berlin, dayStartMinutes: 270)
        #expect(justBefore.today == march(11))
        let after = DayContext(at: berlinMarch(12, 4, 30), calendar: berlin, dayStartMinutes: 270)
        #expect(after.today == march(12))
        #expect(after.nextDayStart == berlinMarch(13, 4, 30))

        // The pure rule on any instant, whatever instant the context was made at.
        #expect(before.day(of: berlinMarch(12, 4, 30)) == march(12))
        #expect(after.day(of: berlinMarch(12, 2)) == march(11))
        #expect(before.timeZone.identifier == "Europe/Berlin")
        #expect(before.dayStartMinutes == 270)
    }

    @Test("Without a day start, today is the calendar day and starts at midnight")
    func midnight() {
        let context = DayContext(at: berlinMarch(12, 0, 30), calendar: berlin, dayStart: .midnight)
        #expect(context.today == march(12))
        #expect(context.startOfToday == berlinMarch(12, 0))
        #expect(context.accountTime(berlinMarch(12, 0, 30)) == berlinMarch(12, 0, 30))
    }

    @Test("Contexts of the same account day are equal; another day or day start is not")
    func equality() {
        let morning = DayContext(at: berlinMarch(12, 9), calendar: berlin, dayStartMinutes: 270)
        let night = DayContext(at: berlinMarch(13, 2), calendar: berlin, dayStartMinutes: 270)
        #expect(morning == night, "02:00 on the 13th is still the 12th with 04:30")
        #expect(morning != DayContext(at: berlinMarch(13, 5), calendar: berlin, dayStartMinutes: 270))
        #expect(morning != DayContext(at: berlinMarch(12, 9), calendar: berlin, dayStartMinutes: 240))
        #expect(morning != DayContext(at: berlinMarch(12, 9), calendar: newYork, dayStartMinutes: 270))
    }

    // MARK: - Daylight saving

    @Test("Spring forward in Berlin: the day starts at 04:30 summer time and lasts 23 hours")
    func springForward() throws {
        // 29 March 2026: 02:00 CET becomes 03:00 CEST.
        let early = DayContext(at: berlinMarch(29, 4, 15), calendar: berlin, dayStartMinutes: 270)
        #expect(early.today == march(28))
        #expect(early.nextDayStart == berlinMarch(29, 4, 30))
        let start = try #require(early.startOfToday)
        let next = try #require(early.nextDayStart)
        #expect(next.timeIntervalSince(start) == 23 * 3_600)

        let late = early.advanced(to: berlinMarch(29, 4, 30))
        #expect(late.today == march(29))
    }

    @Test("A day start in the spring-forward gap starts the day at the first instant after it")
    func dayStartInGap() {
        // 8 March 2026 in New York: 02:00 EST becomes 03:00 EDT, so 02:30 does not exist.
        let context = DayContext(
            at: time(newYork, 2026, 3, 8, 1), calendar: newYork, dayStartMinutes: 150)
        #expect(context.today == CalendarDay(year: 2026, month: 3, day: 7))
        #expect(context.nextDayStart == time(newYork, 2026, 3, 8, 3))
        #expect(context.day(of: time(newYork, 2026, 3, 8, 3)) == CalendarDay(year: 2026, month: 3, day: 8))
    }

    @Test("Fall back in Berlin: the first 02:30 starts the day, and the repeated hour does not turn it back")
    func fallBack() {
        // 25 October 2026: 03:00 CEST becomes 02:00 CET, so 02:00…02:59 happens twice.
        let october25 = CalendarDay(year: 2026, month: 10, day: 25)
        let firstHalfPastTwo = time(berlin, 2026, 10, 25, 2, 30)
        let context = DayContext(at: firstHalfPastTwo, calendar: berlin, dayStartMinutes: 150)
        #expect(context.today == october25)
        #expect(context.startOfToday == firstHalfPastTwo)
        // 02:15 the second time round, after the day began.
        let secondQuarterPastTwo = firstHalfPastTwo.addingTimeInterval(45 * 60)
        #expect(context.day(of: secondQuarterPastTwo) == october25)
        #expect(context.advanced(to: secondQuarterPastTwo) == context)
    }

    // MARK: - Time zone and day start changes

    @Test("The same instant is another day after a trip to Auckland")
    func timeZoneChange() {
        // 13:00 on 11 March in Berlin is 01:00 on 12 March in Auckland.
        let instant = berlinMarch(11, 13)
        let home = DayContext(at: instant, calendar: berlin, dayStartMinutes: 0)
        let away = DayContext(at: instant, calendar: auckland, dayStartMinutes: 0)
        #expect(home.today == march(11))
        #expect(away.today == march(12))
        #expect(away.timeZone.identifier == "Pacific/Auckland")
        // With a 04:00 day start, 01:00 in Auckland is still the 11th there.
        #expect(DayContext(at: instant, calendar: auckland, dayStartMinutes: 240).today == march(11))
    }

    @Test(
        "A later day start moves today back at the same instant",
        arguments: [(0, 12), (90, 12), (180, 11), (360, 11)])
    func dayStartChange(minutes: Int, day: Int) {
        // 02:00 on Thursday the 12th.
        let context = DayContext(at: berlinMarch(12, 2), calendar: berlin, dayStartMinutes: minutes)
        #expect(context.today == march(day))
    }

    @Test("A context keeps the zone it was made in, even from an autoupdating calendar")
    func pinnedCalendar() {
        let context = DayContext(at: berlinMarch(12, 9), calendar: .autoupdatingCurrent, dayStartMinutes: 0)
        #expect(context.calendar != Calendar.autoupdatingCurrent, "the context's calendar must not follow the device")
        #expect(context.timeZone.identifier == Calendar.autoupdatingCurrent.timeZone.identifier)
        // The user's calendar is kept for formatting: a Buddhist calendar stays Buddhist.
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = berlin.timeZone
        let thai = DayContext(at: berlinMarch(12, 9), calendar: buddhist, dayStartMinutes: 0)
        #expect(thai.calendar.identifier == .buddhist)
        #expect(thai.today == march(12), "days stay Gregorian")
    }
}

/// Where readers get their ``DayContext``: the current one and a new one at every change.
@Suite("Day context source", .timeLimit(.minutes(1)))
struct DayContextSourceTests {
    let berlin = DayContextTests.calendar("Europe/Berlin")

    func berlinMarch(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        berlin.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    func march(_ day: Int) -> CalendarDay { CalendarDay(year: 2026, month: 3, day: day) }

    @Test("The current context reads the clock, the calendar and the day start of the moment")
    func current() {
        let world = World(now: berlinMarch(12, 2), calendar: berlin, dayStartMinutes: 270)
        let source = world.source
        #expect(source.current.today == march(11))
        world.set(dayStartMinutes: 0)
        #expect(source.current.today == march(12))
        world.set(now: berlinMarch(12, 23))
        #expect(source.current == DayContext(at: berlinMarch(12, 9), calendar: berlin, dayStartMinutes: 0))
        #expect(source.context(at: berlinMarch(13, 1)).today == march(13))
    }

    @Test("Updates send the current context first, then one per change of the day, without repeats")
    func dayChange() async {
        let world = World(now: berlinMarch(11, 23), calendar: berlin, dayStartMinutes: 0)
        var updates = world.source.updates().makeAsyncIterator()
        #expect(await updates.next()?.today == march(11))

        // A signal that changes nothing sends nothing; the next real change is the next value.
        world.signalDayChange()
        world.set(now: berlinMarch(12, 0, 0))
        world.signalDayChange()
        #expect(await updates.next()?.today == march(12))
    }

    @Test("Updates follow a day-start change that the repository signals")
    func dayStartChange() async {
        let world = World(now: berlinMarch(12, 2), calendar: berlin, dayStartMinutes: 0)
        var updates = world.source.updates().makeAsyncIterator()
        let first = await updates.next()
        #expect(first?.today == march(12))

        world.set(dayStartMinutes: 240)
        world.signalDayChange()
        let moved = await updates.next()
        #expect(moved?.today == march(11))
        #expect(moved?.dayStartMinutes == 240)
    }

    @Test("Updates follow a time-zone change of the calendar provider")
    func timeZoneChange() async {
        // 13:00 on 11 March in Berlin, 01:00 on 12 March in Auckland.
        let world = World(now: berlinMarch(11, 13), calendar: berlin, dayStartMinutes: 0)
        var updates = world.source.updates().makeAsyncIterator()
        #expect(await updates.next()?.timeZone.identifier == "Europe/Berlin")

        world.travel(to: DayContextTests.calendar("Pacific/Auckland"))
        let moved = await updates.next()
        #expect(moved?.timeZone.identifier == "Pacific/Auckland")
        #expect(moved?.today == march(12))
    }

    @Test("A source without signals sends the current context and ends")
    func fixedSource() async {
        let source = DayContextSource.fixed(berlin, dayStartMinutes: 270) { [self] in berlinMarch(12, 2) }
        var received: [DayContext] = []
        for await context in source.updates() { received.append(context) }
        #expect(received.map(\.today) == [march(11)])
    }
}

/// A clock, a calendar provider and a day start the test sets by hand, with the signals a
/// repository and the device send when they change.
private final class World: Sendable {
    private struct State {
        var now: Date
        var calendar: Calendar
        var dayStartMinutes: Int
        var dayChanges: [AsyncStream<Void>.Continuation] = []
        var zoneChanges: [AsyncStream<Void>.Continuation] = []
    }

    private let state: Mutex<State>

    init(now: Date, calendar: Calendar, dayStartMinutes: Int) {
        state = Mutex(State(now: now, calendar: calendar, dayStartMinutes: dayStartMinutes))
    }

    var source: DayContextSource {
        DayContextSource(
            calendars: CalendarProvider(changes: { self.subscribe(zone: true) }) {
                self.state.withLock { $0.calendar }
            },
            now: { self.state.withLock { $0.now } },
            dayStartMinutes: { self.state.withLock { $0.dayStartMinutes } },
            changes: { self.subscribe(zone: false) })
    }

    func set(now: Date) { state.withLock { $0.now = now } }
    func set(dayStartMinutes: Int) { state.withLock { $0.dayStartMinutes = dayStartMinutes } }

    func travel(to calendar: Calendar) {
        let subscribers = state.withLock { state in
            state.calendar = calendar
            return state.zoneChanges
        }
        for subscriber in subscribers { subscriber.yield() }
    }

    func signalDayChange() {
        for subscriber in state.withLock({ $0.dayChanges }) { subscriber.yield() }
    }

    /// A new stream, registered at once, so a signal sent right after the call reaches it.
    private func subscribe(zone: Bool) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        state.withLock { state in
            if zone {
                state.zoneChanges.append(continuation)
            } else {
                state.dayChanges.append(continuation)
            }
        }
        return stream
    }
}
