import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoModel
import Synchronization
import Testing

/// Finding D-1: the device's and the server's Quick Add parsers read "today" the same way,
/// from the account's day start, so the date chip does not move when the server answers.
@Suite("Quick Add: one today for the device's and the server's reading")
struct QuickAddDayStartTests {
    /// A clock reading in a zone with a day start.
    struct Clock: Sendable, CustomTestStringConvertible {
        var zone: String
        var calendar: Calendar.Identifier = .gregorian
        var dayStartMinutes: Int
        var hour: Int
        var minute: Int = 0
        /// The account's day the reading belongs to.
        var today: CalendarDay

        var testDescription: String {
            "\(hour):\(minute) in \(zone) (\(calendar)), day start \(dayStartMinutes) min"
        }

        func calendarAndNow() throws -> (Calendar, Date) {
            var calendar = Calendar(identifier: self.calendar)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let clock = WallTime(hour: hour, minute: minute)
            let now = try #require(CalendarDay(year: 2026, month: 3, day: 12).instant(at: clock, in: calendar))
            return (calendar, now)
        }
    }

    private static let march11 = CalendarDay(year: 2026, month: 3, day: 11)
    private static let march12 = CalendarDay(year: 2026, month: 3, day: 12)

    @Test(
        "Both parsers take today from the same moment",
        arguments: [
            Clock(zone: "Europe/Berlin", dayStartMinutes: 0, hour: 1, minute: 30, today: march12),
            Clock(zone: "Europe/Berlin", dayStartMinutes: 240, hour: 1, minute: 30, today: march11),
            Clock(zone: "Europe/Berlin", dayStartMinutes: 240, hour: 4, today: march12),
            Clock(zone: "America/New_York", dayStartMinutes: 360, hour: 5, minute: 59, today: march11),
            Clock(zone: "Asia/Bangkok", calendar: .buddhist, dayStartMinutes: 120, hour: 0, minute: 15, today: march11),
        ])
    func sameToday(_ clock: Clock) async throws {
        let (calendar, now) = try clock.calendarAndNow()
        let moment = DayStart(minutes: clock.dayStartMinutes).quickAddMoment(at: now, in: calendar)
        #expect(moment.today == clock.today)
        #expect(moment.wallTime == WallTime(hour: clock.hour, minute: clock.minute))
        #expect(moment.isBeforeDayStart == (clock.today != Self.march12))

        let local = LocalQuickAddParser(
            calendar: calendar, now: { now }, dayStartMinutes: { clock.dayStartMinutes })
        let read = try #require(try await local.parse("Call Anna today"))
        #expect(read.tokens.map(\.value) == [.due(.allDay(clock.today))], "the device's chip")

        let asked = Mutex<[(CalendarDay, WallTime)]>([])
        let server = ServerQuickAddParser(
            calendar: calendar, now: { now }, dayStartMinutes: { clock.dayStartMinutes },
            ask: { _, today, wallTime in
                asked.withLock { $0.append((today, wallTime)) }
                return nil
            })
        _ = try await server.answer(for: "Call Anna today")
        let sent = try #require(asked.withLock { $0.first })
        #expect(sent.0 == clock.today, "the day sent to the route")
        #expect(sent.1 == WallTime(hour: clock.hour, minute: clock.minute), "the device's clock")
    }

    /// A line, the words of the route's due chip, and its due as the route answers it when
    /// asked with `today` 11 March and `now` 01:30 (a time already past at `now` is due the
    /// next day). The chip's `text` is the route's label of that due (``label(_:)``).
    struct NightLine: Sendable, CustomTestStringConvertible {
        var line: String
        var chip: String
        var answered: Due
        /// The due both parsers end up with.
        var expected: Due
        var testDescription: String { line }
    }

    @Test(
        "Before the day start, the server's and the device's due agree",
        arguments: [
            // A time alone counts from the clock: its next occurrence.
            NightLine(
                line: "Call Anna 9pm", chip: "9pm", answered: .floating(march11, hour: 21),
                expected: .floating(march12, hour: 21)),
            NightLine(
                line: "Call Anna 3am", chip: "3am", answered: .floating(march11, hour: 3),
                expected: .floating(march12, hour: 3)),
            NightLine(
                line: "Call Anna 1am", chip: "1am", answered: .floating(march12, hour: 1),
                expected: .floating(march12.adding(days: 1), hour: 1)),
            // An offset in hours, from the clock.
            NightLine(
                line: "Call Anna in 2 hours", chip: "in 2 hours", answered: .floating(march11, hour: 3, minute: 30),
                expected: .floating(march12, hour: 3, minute: 30)),
            // Date words count from the account's day, as sent.
            NightLine(
                line: "Call Anna tomorrow", chip: "tomorrow", answered: .allDay(march12), expected: .allDay(march12)),
            NightLine(
                line: "Call Anna tomorrow 9pm", chip: "tomorrow", answered: .floating(march12, hour: 21),
                expected: .floating(march12, hour: 21)),
            NightLine(
                line: "Call Anna today 9pm", chip: "today", answered: .floating(march11, hour: 21),
                expected: .floating(march11, hour: 21)),
        ])
    func nightLinesAgree(_ night: NightLine) async throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let now = try #require(Self.march12.instant(at: WallTime(hour: 1, minute: 30), in: berlin))
        let start = try #require(night.line.range(of: night.chip))
        let utf16 = (
            night.line.utf16.distance(from: night.line.startIndex, to: start.lowerBound),
            night.line.utf16.distance(from: night.line.startIndex, to: start.upperBound)
        )
        let answer = QuickAddParseAnswer(
            title: "Call Anna", fields: .init(due: night.answered),
            chips: [.init(kind: "due", text: Self.label(night.answered), start: utf16.0, end: utf16.1)])
        let server = ServerQuickAddParser(
            calendar: berlin, now: { now }, dayStartMinutes: { 240 },
            ask: { _, today, _ in
                #expect(today == Self.march11)
                return answer
            })
        let local = LocalQuickAddParser(calendar: berlin, now: { now }, dayStartMinutes: { 240 })

        let fromServer = try #require(try await server.parse(night.line))
        let fromDevice = try #require(try await local.parse(night.line))
        let serverDue = fromServer.tokens.compactMap { if case let .due(due) = $0.value { due } else { nil } }
        let deviceDue = fromDevice.tokens.compactMap { if case let .due(due) = $0.value { due } else { nil } }
        #expect(serverDue.first == night.expected, "the server's reading")
        #expect(Set(serverDue).count == 1)
        #expect(deviceDue.first == night.expected, "the device's reading")
    }

    /// The route's label on a `due` chip, as in "Fri 11 Dec 15:00": a due chip's `text`
    /// is not the line's words (server-contract.md, "Quick-add parse"; the pinned fixture).
    static func label(_ due: Due) -> String {
        let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let day = "\(weekdays[due.date.isoWeekday - 1]) \(due.date.day) \(months[due.date.month - 1])"
        guard let time = due.time else { return day }
        return day + " " + String(format: "%02d:%02d", time.hour, time.minute)
    }

    @Test("From the day start on, the server's answer is taken as it is")
    func afterDayStartUnchanged() async throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let now = try #require(Self.march12.instant(at: WallTime(hour: 4, minute: 30), in: berlin))
        let moment = DayStart(minutes: 240).quickAddMoment(at: now, in: berlin)
        let answer = QuickAddParseAnswer(
            title: "Call Anna", fields: .init(due: .floating(Self.march12, hour: 21)),
            chips: [.init(kind: "due", text: Self.label(.floating(Self.march12, hour: 21)), start: 10, end: 13)])
        #expect(QuickAddParseMapping.datingClockWords(of: answer, in: "Call Anna 9pm", at: moment) == answer)
    }
}
