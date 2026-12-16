import Foundation
import Testing
@testable import OpenTodoModel

@Suite("Today and the days after it")
struct TodayAheadTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    /// Wednesday 11 March 2026, 11:00 in Berlin.
    private let now = Date(timeIntervalSince1970: 1_773_223_200)
    private let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func task(
        _ id: TaskID, due: Due? = nil, deadline: CalendarDay? = nil, start: CalendarDay? = nil, evening: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, deadline: deadline, start: start.map(StartValue.date),
            evening: evening, createdAt: now.addingTimeInterval(-86_400))
    }

    @Test("Each task joins once, on its first day: by due date, start day or deadline")
    func joining() {
        let ahead = TodayAhead(
            tasks: [
                task("late", due: .allDay(today.adding(days: -1))),
                task("now", due: .allDay(today)),
                task("tomorrow", due: .allDay(today.adding(days: 1))),
                task("starts", start: today.adding(days: 2)),
                task("deadline", deadline: today.adding(days: 2)),
                task("last", due: .floating(today.adding(days: 6), hour: 9)),
            ], through: today.adding(days: 6))
        #expect(ahead.buckets(now: now, calendar: calendar).all.map(\.id) == ["late", "now"])
        let days = ahead.joining(after: now, calendar: calendar)
        #expect(days.map(\.day) == [1, 2, 6].map { today.adding(days: $0) })
        #expect(days.map { Set($0.buckets.all.map(\.id)) } == [["tomorrow"], ["starts", "deadline"], ["last"]])
    }

    @Test("Without a last day nothing is known about the days after today")
    func onlyToday() {
        let ahead = TodayAhead(TodayBuckets(today: [task("now", due: .allDay(today))]))
        #expect(ahead.through == nil)
        #expect(ahead.joining(after: now, calendar: calendar).isEmpty)
    }

    @Test("The same list, read two days later: what was ahead is in Today, the rest is overdue")
    func laterToday() {
        let ahead = TodayAhead(
            tasks: [task("now", due: .allDay(today)), task("friday", due: .allDay(today.adding(days: 2)))],
            through: today.adding(days: 6))
        let friday = ahead.buckets(now: now.addingTimeInterval(2 * 86_400), calendar: calendar)
        #expect(friday.overdue.map(\.id) == ["now"])
        #expect(friday.today.map(\.id) == ["friday"])
    }
}
