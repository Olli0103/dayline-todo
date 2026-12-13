import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// Due labels and task rows count from the account's day start (`user_prefs.day_start`,
/// issue #218), as the Today and Upcoming lists do: with 04:30, at 02:00 on Thursday it is
/// still Wednesday, so nothing in Today reads "Yesterday" or "Overdue".
@Suite("Due labels and rows: day start")
struct DayStartPresentationTests {
    static let berlin = Fixtures.referenceCalendar
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")

    /// `hour`:`minute` Berlin time on `day` March 2026 (Wednesday the 11th).
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        berlin.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    static func march(_ day: Int) -> CalendarDay { CalendarDay(year: 2026, month: 3, day: day) }

    static func due(
        _ due: Due, at now: Date, locale: Locale = english, dayStart: Int = 270, omittingDay: CalendarDay? = nil
    ) -> DuePresentation {
        DuePresentation(
            due: due, now: now, calendar: berlin, locale: locale, omittingDay: omittingDay, dayStartMinutes: dayStart)
    }

    @Test("At 02:00 on Thursday with 04:30: Wednesday is Today, Tuesday is overdue since yesterday")
    func beforeDayStart() {
        let now = Self.at(12, 2)
        let wednesday = Self.due(.allDay(Self.march(11)), at: now)
        #expect(wednesday.text == "Today")
        #expect(!wednesday.isOverdue)
        #expect(wednesday.bucket == .today)
        #expect(Self.due(.allDay(Self.march(11)), at: now, locale: Self.german).text == "Heute")
        #expect(Self.due(.floating(Self.march(11), hour: 23), at: now).text == "Today, 23:00")

        let tuesday = Self.due(.allDay(Self.march(10)), at: now)
        #expect(tuesday.text == "Overdue since yesterday")
        #expect(tuesday.isOverdue)
        #expect(Self.due(.allDay(Self.march(9)), at: now).text == "Overdue for 2 days")

        #expect(Self.due(.allDay(Self.march(12)), at: now).text == "Tomorrow")
        #expect(Self.due(.floating(Self.march(12), hour: 1), at: now).text == "Tomorrow, 01:00")

        // Counted from midnight, the same instant reads a day later.
        #expect(Self.due(.allDay(Self.march(11)), at: now, dayStart: 0).text == "Overdue since yesterday")
        #expect(Self.due(.allDay(Self.march(12)), at: now, dayStart: 0).text == "Today")
    }

    @Test("From 04:30 on, the calendar day")
    func afterDayStart() {
        for (hour, minute) in [(4, 30), (9, 0), (23, 59)] {
            let now = Self.at(12, hour, minute)
            #expect(Self.due(.allDay(Self.march(12)), at: now).text == "Today", "\(hour):\(minute)")
            #expect(Self.due(.allDay(Self.march(11)), at: now).text == "Overdue since yesterday")
        }
        #expect(Self.due(.allDay(Self.march(11)), at: Self.at(12, 4, 29)).text == "Today")
    }

    @Test("A completed task's past due reads Yesterday from the account's day")
    func completedYesterday() {
        let presentation = DuePresentation(
            due: .allDay(Self.march(10)), now: Self.at(12, 2), calendar: Self.berlin, locale: Self.english,
            isCompleted: true, dayStartMinutes: 270)
        #expect(presentation.text == "Yesterday")
        #expect(!presentation.isOverdue)
    }

    @Test("Spring forward (29 March 2026): at 05:00 summer time the 29th is Today, the 28th overdue")
    func springForward() {
        // 4 h 30 min of elapsed time after midnight is 05:30 summer time on this day; the
        // day start is 04:30 on the wall clock.
        let now = Self.at(29, 5)
        #expect(Self.due(.allDay(Self.march(29)), at: now).text == "Today")
        #expect(Self.due(.allDay(Self.march(28)), at: now).text == "Overdue since yesterday")
        #expect(Self.due(.allDay(Self.march(30)), at: now).text == "Tomorrow")
        // Before the day start (04:15 summer time) it is still the 28th.
        #expect(Self.due(.allDay(Self.march(28)), at: Self.at(29, 4, 15)).text == "Today")
    }

    @Test("Fall back (25 October 2026): at 04:00 winter time the 24th is still Today")
    func fallBack() {
        let october = { (day: Int, hour: Int, minute: Int) in
            Self.berlin.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
        }
        let day24 = CalendarDay(year: 2026, month: 10, day: 24)
        #expect(Self.due(.allDay(day24), at: october(25, 4, 0)).text == "Today")
        #expect(Self.due(.allDay(day24), at: october(25, 4, 30)).text == "Overdue since yesterday")
    }

    // MARK: - Rows

    static func task(due: Due? = nil, deadline: CalendarDay? = nil, sector: String? = nil) -> TaskItem {
        TaskItem(
            id: "t", title: "Water the plants", due: due, deadline: deadline,
            sector: sector.flatMap { TimeSector(wireValue: $0) }, createdAt: at(1, 9), position: 0)
    }

    static func row(
        _ task: TaskItem, context: TaskRowContext = .standard, at now: Date, dayStart: Int = 270
    ) -> TaskRowPresentation {
        TaskRowPresentation(
            task: task, projectName: nil, context: context, now: now, calendar: berlin, locale: english,
            firstWeekday: 2, dayStartMinutes: dayStart)
    }

    @Test("A row in Today at 02:00: Wednesday's all-day task shows no date, its timed one only the time")
    func todayRow() throws {
        let now = Self.at(12, 2)
        #expect(Self.row(Self.task(due: .allDay(Self.march(11))), context: .today, at: now).due == nil)
        let timed = try #require(
            Self.row(Self.task(due: .floating(Self.march(11), hour: 18)), context: .today, at: now).due)
        #expect(timed.text == "18:00")
        // Counted from midnight it would read "Overdue since yesterday" in Today.
        let midnight = Self.row(Self.task(due: .allDay(Self.march(11))), context: .today, at: now, dayStart: 0)
        #expect(midnight.due?.text == "Overdue since yesterday")
    }

    @Test("Deadlines and sectors in a row count from the account's day too")
    func deadlineAndSector() throws {
        let now = Self.at(12, 2)
        let deadline = try #require(Self.row(Self.task(deadline: Self.march(11)), at: now).deadline)
        #expect(deadline.text == "Deadline today")
        #expect(!deadline.isPassed)
        #expect(Self.row(Self.task(deadline: Self.march(11)), at: Self.at(12, 5)).deadline?.isPassed == true)

        // 02:00 on Monday 16 March is still Sunday the 15th: week 11 is still This week.
        let monday = Self.at(16, 2)
        #expect(Self.row(Self.task(sector: "2026-W11"), at: monday).sector?.text == "This week")
        #expect(Self.row(Self.task(sector: "2026-W12"), at: monday).sector?.text == "Next week")
        #expect(Self.row(Self.task(sector: "2026-W12"), at: Self.at(16, 5)).sector?.text == "This week")
    }

    @Test("Under an Upcoming heading at 02:00, the day after the account's today reads as Tomorrow's time only")
    func upcomingRow() throws {
        let now = Self.at(12, 2)
        let task = Self.task(due: .floating(Self.march(12), hour: 9))
        let row = Self.row(task, context: .upcoming(Self.march(12)), at: now)
        #expect(try #require(row.due).text == "09:00")
        #expect(Self.row(Self.task(due: .allDay(Self.march(12))), at: now).due?.text == "Tomorrow")
    }
}
