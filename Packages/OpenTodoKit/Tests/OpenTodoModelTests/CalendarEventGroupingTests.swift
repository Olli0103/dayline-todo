import Foundation
import Testing
@testable import OpenTodoModel

/// Which events a day lists, and in what order (issue #322): all-day events first, then
/// by time; events over several days; time zones; the account's day start.
@Suite("Calendar event grouping")
struct CalendarEventGroupingTests {
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    let berlin = Self.calendar("Europe/Berlin")
    let newYork = Self.calendar("America/New_York")

    func march(_ day: Int) -> CalendarDay { CalendarDay(year: 2026, month: 3, day: day) }

    func at(_ calendar: Calendar, _ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 3) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    func timed(_ id: String, _ start: Date, _ end: Date, title: String? = nil) -> CalendarEvent {
        CalendarEvent(
            id: id, calendarID: "c", calendarTitle: "Calendar", title: title ?? id, time: .timed(start: start, end: end))
    }

    func allDay(_ id: String, _ first: CalendarDay, _ last: CalendarDay? = nil, title: String? = nil) -> CalendarEvent {
        CalendarEvent(
            id: id, calendarID: "c", calendarTitle: "Calendar", title: title ?? id,
            time: .allDay(first: first, last: last ?? first))
    }

    func ids(_ occurrences: [CalendarEventOccurrence]) -> [String] { occurrences.map(\.event.id) }

    @Test("All-day events come first, then the timed ones by start, end and title")
    func order() {
        let events = [
            timed("lunch", at(berlin, 11, 12), at(berlin, 11, 13)),
            timed("stand-up", at(berlin, 11, 9, 30), at(berlin, 11, 9, 45)),
            allDay("birthday", march(11)),
            timed("review-long", at(berlin, 11, 9, 30), at(berlin, 11, 11)),
            allDay("trip", march(10), march(12)),
            timed("b-call", at(berlin, 11, 15), at(berlin, 11, 16), title: "Call"),
            timed("a-call", at(berlin, 11, 15), at(berlin, 11, 16), title: "Call"),
            timed("Zebra", at(berlin, 11, 17), at(berlin, 11, 18), title: "zebra"),
            timed("apple", at(berlin, 11, 17), at(berlin, 11, 18), title: "Apple"),
        ]
        let listed = CalendarEventGrouping.occurrences(of: events, on: march(11), calendar: berlin)
        #expect(
            ids(listed) == [
                // The trip began a day earlier: before the birthday.
                "trip", "birthday",
                // Same start: the earlier end first.
                "stand-up", "review-long", "lunch",
                // Same times and titles: by identifier.
                "a-call", "b-call",
                // Same times: by title, ignoring case.
                "apple", "Zebra",
            ])
        #expect(listed.prefix(2).allSatisfy { $0.span.isAllDay })
        #expect(listed[2].span == .timed(start: at(berlin, 11, 9, 30), end: at(berlin, 11, 9, 45)))
    }

    @Test("Other days' events are left out")
    func otherDays() {
        let events = [
            allDay("yesterday", march(10)),
            timed("tomorrow", at(berlin, 12, 9), at(berlin, 12, 10)),
            timed("today", at(berlin, 11, 9), at(berlin, 11, 10)),
        ]
        #expect(ids(CalendarEventGrouping.occurrences(of: events, on: march(11), calendar: berlin)) == ["today"])
    }

    @Test("An all-day event over several days is on each of its days, with its position")
    func allDayOverSeveralDays() {
        let trip = allDay("trip", march(13), march(15))
        let byDay = CalendarEventGrouping.byDay(
            [trip], days: (12...16).map(march), calendar: berlin)
        #expect(byDay.keys.sorted() == [march(13), march(14), march(15)])
        #expect(byDay[march(13)]?.first?.position == CalendarEventDayPosition(index: 1, count: 3))
        #expect(byDay[march(14)]?.first?.position == CalendarEventDayPosition(index: 2, count: 3))
        #expect(byDay[march(15)]?.first?.position == CalendarEventDayPosition(index: 3, count: 3))
        #expect(byDay[march(15)]?.first?.span == .allDay)
    }

    @Test("A single all-day event has no position")
    func singleAllDay() {
        let listed = CalendarEventGrouping.occurrences(of: [allDay("x", march(11))], on: march(11), calendar: berlin)
        #expect(listed.first?.position == nil)
        #expect(listed.first?.span == .allDay)
    }

    @Test("A timed event over midnight starts on one day and ends on the next")
    func overnight() {
        let train = timed("train", at(berlin, 12, 22, 30), at(berlin, 13, 6, 15))
        let first = CalendarEventGrouping.occurrences(of: [train], on: march(12), calendar: berlin)
        let second = CalendarEventGrouping.occurrences(of: [train], on: march(13), calendar: berlin)
        #expect(first.first?.span == .starts(at: at(berlin, 12, 22, 30)))
        #expect(second.first?.span == .ends(at: at(berlin, 13, 6, 15)))
        #expect(first.first?.position == CalendarEventDayPosition(index: 1, count: 2))
        #expect(second.first?.position == CalendarEventDayPosition(index: 2, count: 2))
        #expect(CalendarEventGrouping.occurrences(of: [train], on: march(14), calendar: berlin).isEmpty)
    }

    @Test("A timed event over three days takes the middle day whole")
    func threeDays() {
        let conference = timed("conference", at(berlin, 11, 9), at(berlin, 13, 17))
        let middle = CalendarEventGrouping.occurrences(of: [conference], on: march(12), calendar: berlin)
        #expect(middle.first?.span == .allDay)
        #expect(middle.first?.position == CalendarEventDayPosition(index: 2, count: 3))
    }

    @Test("A timed event from midnight to midnight is all day")
    func midnightToMidnight() {
        let day = timed("day", at(berlin, 11, 0), at(berlin, 12, 0))
        let listed = CalendarEventGrouping.occurrences(of: [day], on: march(11), calendar: berlin)
        #expect(listed.first?.span == .allDay)
        #expect(listed.first?.position == nil)
        #expect(CalendarEventGrouping.occurrences(of: [day], on: march(12), calendar: berlin).isEmpty)
        #expect(CalendarEventGrouping.occurrences(of: [day], on: march(10), calendar: berlin).isEmpty)
    }

    @Test("An event ending as the day begins is not on that day; one without length is on its start's day")
    func boundaries() {
        let endsAtMidnight = timed("late", at(berlin, 10, 23), at(berlin, 11, 0))
        let reminder = timed("moment", at(berlin, 11, 0), at(berlin, 11, 0))
        let listed = CalendarEventGrouping.occurrences(of: [endsAtMidnight, reminder], on: march(11), calendar: berlin)
        #expect(ids(listed) == ["moment"])
        #expect(listed.first?.span == .timed(start: at(berlin, 11, 0), end: at(berlin, 11, 0)))
        #expect(
            ids(CalendarEventGrouping.occurrences(of: [endsAtMidnight, reminder], on: march(10), calendar: berlin))
                == ["late"])
    }

    @Test("An event that ended before the day began is ordered by the day's start")
    func endingEventFirst() {
        let train = timed("train", at(berlin, 10, 22), at(berlin, 11, 6))
        let early = timed("early", at(berlin, 11, 5), at(berlin, 11, 5, 30))
        let listed = CalendarEventGrouping.occurrences(of: [early, train], on: march(11), calendar: berlin)
        #expect(ids(listed) == ["train", "early"])
    }

    @Test("Timed events are on the viewer's day: an evening in New York is the next morning in Berlin")
    func timeZones() {
        // 20:00 on 11 March in New York (EDT) is 01:00 on 12 March in Berlin (CET).
        let call = timed("call", at(newYork, 11, 20), at(newYork, 11, 21))
        #expect(CalendarEventGrouping.occurrences(of: [call], on: march(12), calendar: berlin).count == 1)
        #expect(CalendarEventGrouping.occurrences(of: [call], on: march(11), calendar: berlin).isEmpty)
        #expect(CalendarEventGrouping.occurrences(of: [call], on: march(11), calendar: newYork).count == 1)
    }

    @Test("All-day events float: the same dates in every zone")
    func allDayFloats() {
        let holiday = allDay("holiday", march(11))
        #expect(CalendarEventGrouping.occurrences(of: [holiday], on: march(11), calendar: newYork).count == 1)
        #expect(CalendarEventGrouping.occurrences(of: [holiday], on: march(11), calendar: berlin).count == 1)
        #expect(CalendarEventGrouping.occurrences(of: [holiday], on: march(12), calendar: newYork).isEmpty)
    }

    @Test("With a day start of 04:30, an event at 02:00 is on the previous day")
    func dayStart() {
        let dayStart = DayStart(minutes: 270)
        let late = timed("late", at(berlin, 12, 2), at(berlin, 12, 3))
        let morning = timed("morning", at(berlin, 12, 5), at(berlin, 12, 6))
        let holiday = allDay("holiday", march(12))
        let events = [late, morning, holiday]
        let wednesday = CalendarEventGrouping.occurrences(of: events, on: march(11), dayStart: dayStart, calendar: berlin)
        let thursday = CalendarEventGrouping.occurrences(of: events, on: march(12), dayStart: dayStart, calendar: berlin)
        #expect(ids(wednesday) == ["late"])
        #expect(wednesday.first?.span == .timed(start: at(berlin, 12, 2), end: at(berlin, 12, 3)))
        // The all-day event keeps its date.
        #expect(ids(thursday) == ["holiday", "morning"])
    }

    @Test("With a day start, an event across the day start starts and ends on the account's days")
    func acrossDayStart() {
        let dayStart = DayStart(minutes: 270)
        // 03:00 to 06:00 on 12 March: 03:00 is still 11 March's, 06:00 is 12 March's.
        let event = timed("x", at(berlin, 12, 3), at(berlin, 12, 6))
        let first = CalendarEventGrouping.occurrences(of: [event], on: march(11), dayStart: dayStart, calendar: berlin)
        let second = CalendarEventGrouping.occurrences(of: [event], on: march(12), dayStart: dayStart, calendar: berlin)
        #expect(first.first?.span == .starts(at: at(berlin, 12, 3)))
        #expect(second.first?.span == .ends(at: at(berlin, 12, 6)))
        #expect(first.first?.position == CalendarEventDayPosition(index: 1, count: 2))
    }

    @Test("On the spring-forward Sunday the day still runs from day start to day start")
    func daylightSaving() {
        // Berlin moves to summer time on 29 March 2026 at 02:00.
        let dayStart = DayStart(minutes: 270)
        let event = timed("x", at(berlin, 29, 4), at(berlin, 29, 4, 20))
        #expect(
            CalendarEventGrouping.occurrences(of: [event], on: march(28), dayStart: dayStart, calendar: berlin)
                .count == 1)
        #expect(
            CalendarEventGrouping.occurrences(of: [event], on: march(29), dayStart: dayStart, calendar: berlin)
                .isEmpty)
    }

    @Test("The days with events are exactly the days that list one, within the range asked for")
    func daysWithEvents() {
        let events = [
            timed("late", at(berlin, 10, 23), at(berlin, 11, 0)),
            timed("moment", at(berlin, 13, 0), at(berlin, 13, 0)),
            timed("overnight", at(berlin, 14, 22), at(berlin, 15, 6)),
            timed("three days", at(berlin, 17, 20), at(berlin, 19, 8)),
            timed("new york evening", at(newYork, 21, 20), at(newYork, 21, 21)),
            timed("before day start", at(berlin, 24, 2), at(berlin, 24, 3)),
            timed("spring forward", at(berlin, 29, 4), at(berlin, 29, 4, 20)),
            allDay("trip", march(25), march(27)),
            allDay("last day", march(31)),
        ]
        let range = march(9)...march(31)
        for dayStart in [DayStart.midnight, DayStart(minutes: 270)] {
            var expected: [CalendarDay] = []
            var day = range.lowerBound
            while day <= range.upperBound {
                if !CalendarEventGrouping.occurrences(of: events, on: day, dayStart: dayStart, calendar: berlin).isEmpty {
                    expected.append(day)
                }
                day = day.adding(days: 1)
            }
            #expect(
                CalendarEventGrouping.days(with: events, in: range, dayStart: dayStart, calendar: berlin) == expected,
                "Day start \(dayStart)")
        }
        // Only the range asked for: the trip's days before it are left out.
        #expect(
            CalendarEventGrouping.days(with: events, in: march(26)...march(30), calendar: berlin)
                == [march(26), march(27), march(29)])
        #expect(CalendarEventGrouping.days(with: [], in: range, calendar: berlin).isEmpty)
    }

    @Test("The interval to read runs from the first day's start to the start of the day after the last")
    func interval() throws {
        let dayStart = DayStart(minutes: 270)
        let range = try #require(
            CalendarEventGrouping.interval(from: march(11), through: march(13), dayStart: dayStart, calendar: berlin))
        #expect(range.lowerBound == at(berlin, 11, 4, 30))
        #expect(range.upperBound == at(berlin, 14, 4, 30))
        let oneDay = try #require(CalendarEventGrouping.interval(from: march(11), through: march(10), calendar: berlin))
        #expect(oneDay == at(berlin, 11, 0)..<at(berlin, 12, 0))
    }

    @Test("EventKit's all-day event ends at the last second of its last day or at midnight after it")
    func eventKitAllDay() {
        let first = at(berlin, 13, 0)
        #expect(
            CalendarEventTime.allDay(start: first, end: at(berlin, 15, 23, 59).addingTimeInterval(59), in: berlin)
                == .allDay(first: march(13), last: march(15)))
        #expect(
            CalendarEventTime.allDay(start: first, end: at(berlin, 16, 0), in: berlin)
                == .allDay(first: march(13), last: march(15)))
        #expect(CalendarEventTime.allDay(start: first, end: first, in: berlin) == .allDay(first: march(13), last: march(13)))
    }

    @Test("Opening Calendar starts at the event's start")
    func start() {
        #expect(timed("x", at(berlin, 11, 9), at(berlin, 11, 10)).start(in: berlin) == at(berlin, 11, 9))
        #expect(allDay("y", march(11)).start(in: berlin) == at(berlin, 11, 0))
    }
}
