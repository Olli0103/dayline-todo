import Foundation
import Testing

@testable import OpenTodoModel

/// WP-27c (issue #100): `day_part` and `sector` in the model, and the list rules that read
/// them. Each rule's upstream quote is on the code it tests (DayPartsAndSectors.swift,
/// TaskItem.isInInbox, TodayBucketing).
@Suite("Day parts and time sectors")
struct DayPartsAndSectorsTests {
    /// Wednesday 11 March 2026, 10:00 UTC (11:00 in Berlin).
    let now = Date(timeIntervalSince1970: 1_773_223_200)
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    var berlin: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func task(
        _ id: TaskID, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, evening: Bool = false,
        dayPart: DayPart? = nil, sector: String? = nil, project: ProjectID? = nil, position: Double = 0
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, deadline: deadline, start: start, evening: evening,
            dayPart: dayPart, sector: sector.flatMap(TimeSector.init(wireValue:)), projectID: project,
            createdAt: now, position: position)
    }

    // MARK: Day parts

    @Test("day_part reads morning and afternoon; anything else, evening included, is none")
    func dayPartWireValues() {
        #expect(DayPart(wireValue: "morning") == .morning)
        #expect(DayPart(wireValue: "afternoon") == .afternoon)
        for other in ["evening", "night", "Morning", ""] {
            #expect(DayPart(wireValue: other) == nil, "\(other)")
        }
        #expect(DayPart.allCases.map(\.wireValue) == ["morning", "afternoon"])
    }

    @Test("A time is in the morning before 12:00, the afternoon until 17:59, the evening from 18:00")
    func partOfTime() {
        #expect(PartOfDay(time: WallTime(hour: 0)) == .morning)
        #expect(PartOfDay(time: WallTime(hour: 11, minute: 59)) == .morning)
        #expect(PartOfDay(time: WallTime(hour: 12)) == .afternoon)
        #expect(PartOfDay(time: WallTime(hour: 17, minute: 59)) == .afternoon)
        #expect(PartOfDay(time: WallTime(hour: 18)) == .evening)
        #expect(PartOfDay(time: WallTime(hour: 23, minute: 59)) == .evening)
    }

    @Test("A task's part is Evening when the flag is set, whatever day_part holds")
    func eveningWins() {
        #expect(task("a").partOfDay == nil)
        #expect(task("m", dayPart: .morning).partOfDay == .morning)
        #expect(task("f", dayPart: .afternoon).partOfDay == .afternoon)
        #expect(task("e", evening: true).partOfDay == .evening)
        // An older client set This Evening on a Morning task: Evening; clearing the flag
        // shows Morning again (openspec day-parts, "Older client sets This Evening").
        var older = task("o", evening: true, dayPart: .morning)
        #expect(older.partOfDay == .evening)
        older.evening = false
        #expect(older.partOfDay == .morning)
    }

    @Test("Today places a task by its part, else by its due time in the viewer's zone")
    func placedPart() {
        let d = today
        #expect(task("untimed", due: .allDay(d)).placedPartOfDay(calendar: berlin) == nil)
        #expect(task("09", due: .floating(d, hour: 9)).placedPartOfDay(calendar: berlin) == .morning)
        #expect(task("14", due: .floating(d, hour: 14)).placedPartOfDay(calendar: berlin) == .afternoon)
        #expect(task("20", due: .floating(d, hour: 20)).placedPartOfDay(calendar: berlin) == .evening)
        // "Explicit part wins over the time": due at 20:00, set to Morning.
        #expect(task("20m", due: .floating(d, hour: 20), dayPart: .morning).placedPartOfDay(calendar: berlin) == .morning)
        #expect(task("09e", due: .floating(d, hour: 9), evening: true).placedPartOfDay(calendar: berlin) == .evening)
        // A zoned due is placed by the viewer's time: 06:00 in Tokyo is 22:00 in Berlin.
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        #expect(
            task("tokyo", due: .zoned(d.adding(days: 1), hour: 6, timeZone: tokyo)).placedPartOfDay(calendar: berlin)
                == .evening)
    }

    @Test("Grouped by day part: Today, Morning, Afternoon, This Evening; empty groups left out")
    func groupedToday() {
        let d = today
        // openspec day-parts, "A planned day": an untimed task, a Morning task, a task due
        // at 14:00 and an evening task.
        let tasks = [
            task("untimed", due: .allDay(d), position: 1),
            task("morning", due: .allDay(d), dayPart: .morning, position: 2),
            task("at-14", due: .floating(d, hour: 14), position: 3),
            task("evening", due: .allDay(d), evening: true, position: 4),
            // "Explicit part wins over the time".
            task("at-20-morning", due: .floating(d, hour: 20), dayPart: .morning, position: 5),
            task("at-07", due: .floating(d, hour: 7), position: 6),
            task("at-19", due: .floating(d, hour: 19), position: 7),
            task("deadline-today", deadline: d, position: 8),
            task("overdue-morning", due: .allDay(d.adding(days: -1)), dayPart: .morning, position: 9),
        ]
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        let grouped = buckets.groupedByDayPart(calendar: berlin)
        #expect(grouped.anyTime.map(\.id) == ["untimed", "deadline-today"])
        // Today's order while day parts are on (issue #166): "Within a part, tasks with a
        // due time SHALL come by time, then those without" (openspec day-parts, "Part of
        // the day in the due order", which applies "in Today under every grouping").
        #expect(grouped.morning.map(\.id) == ["at-07", "at-20-morning", "morning"])
        #expect(grouped.afternoon.map(\.id) == ["at-14"])
        #expect(grouped.evening.map(\.id) == ["at-19", "evening"])
        #expect(grouped.parts == [nil, .morning, .afternoon, .evening])
        // Earlier is not grouped and keeps its task; every day task is in one group.
        #expect(buckets.overdue.map(\.id) == ["overdue-morning"])
        #expect(Set(grouped.all.map(\.id)) == Set((buckets.today + buckets.evening).map(\.id)))
        #expect(grouped.all.count == buckets.today.count + buckets.evening.count)

        // Turning day parts off: the buckets are as they were (the 14:00 task in the day
        // group); grouping writes nothing, so the tasks are unchanged.
        #expect(buckets.today.map(\.id).contains("at-14"))
        #expect(buckets.evening.map(\.id) == ["evening"])

        let onlyAfternoon = TodayBucketing.buckets(for: [tasks[2]], now: now, calendar: berlin)
            .groupedByDayPart(calendar: berlin)
        #expect(onlyAfternoon.parts == [.afternoon])
    }

    @Test("A day part changes no list: not the Inbox, not Today, not Upcoming")
    func dayPartChangesNoList() {
        let plain = task("plain")
        let parted = task("parted", dayPart: .afternoon)
        #expect(plain.isInInbox && parted.isInInbox)
        #expect(parted.isInAnytime)
        #expect(TodayBucketing.todayGroup(for: parted, now: now, calendar: berlin) == nil)
        let dated = task("dated", due: .allDay(today), dayPart: .morning)
        #expect(TodayBucketing.todayGroup(for: dated, now: now, calendar: berlin) == .today)
    }

    // MARK: Time sectors

    @Test(
        "Sectors the server accepts are read as periods",
        arguments: [
            ("2026-W45", TimeSector.Period.Kind.week, 2026, 45), ("2026-W01", .week, 2026, 1),
            // "Valid week 53": 2026 has 53 ISO weeks.
            ("2026-W53", .week, 2026, 53), ("2026-11", .month, 2026, 11), ("2026-01", .month, 2026, 1),
            ("2026-Q4", .quarter, 2026, 4), ("2000-Q1", .quarter, 2000, 1), ("2999-12", .month, 2999, 12),
        ])
    func validSectors(text: String, kind: TimeSector.Period.Kind, year: Int, number: Int) throws {
        let sector = try #require(TimeSector(wireValue: text))
        let period = try #require(sector.period)
        #expect(period.kind == kind && period.year == year && period.number == number)
        #expect(period.wireValue == text)
        #expect(sector.wireValue == text)
    }

    @Test(
        "Values the server refuses are no period, but a stored one is kept as it came",
        arguments: [
            // openspec time-sectors, "Invalid values refused".
            "2026-W54", "2027-W53", "2026-13", "2026-Q5", "this week", "1999-Q1",
            "2026-W5", "2026-1", "2026-Q", "26-11", "2026-00", "2026-W00", "2026-Q0", "3000-01", "2026-11-01",
            "２０２６-11",
        ])
    func invalidSectors(text: String) throws {
        #expect(TimeSector.Period(wireValue: text) == nil)
        let kept = try #require(TimeSector(wireValue: text))
        #expect(kept.period == nil)
        #expect(kept.wireValue == text)
        #expect(!kept.isCarriedOver(today: today))
    }

    @Test("The empty string is no sector")
    func emptySector() {
        #expect(TimeSector(wireValue: "") == nil)
    }

    @Test("A period's first and last day")
    func periodRange() throws {
        func range(_ text: String) throws -> String {
            let period = try #require(TimeSector.Period(wireValue: text))
            return "\(period.firstDay)…\(period.lastDay)"
        }
        #expect(try range("2026-W45") == "2026-11-02…2026-11-08")
        #expect(try range("2026-W01") == "2025-12-29…2026-01-04")
        #expect(try range("2026-W53") == "2026-12-28…2027-01-03")
        #expect(try range("2026-02") == "2026-02-01…2026-02-28")
        #expect(try range("2028-02") == "2028-02-01…2028-02-29")
        #expect(try range("2026-12") == "2026-12-01…2026-12-31")
        #expect(try range("2026-Q4") == "2026-10-01…2026-12-31")
        #expect(try range("2026-Q1") == "2026-01-01…2026-03-31")
    }

    @Test("The week, month and quarter that contain a day")
    func containing() {
        #expect(TimeSector.week(containing: today).wireValue == "2026-W11")
        #expect(TimeSector.month(containing: today).wireValue == "2026-03")
        #expect(TimeSector.quarter(containing: today).wireValue == "2026-Q1")
        // ISO weeks cross the new year.
        #expect(TimeSector.week(containing: CalendarDay(year: 2027, month: 1, day: 1)).wireValue == "2026-W53")
        #expect(TimeSector.week(containing: CalendarDay(year: 2025, month: 12, day: 29)).wireValue == "2026-W01")
        #expect(TimeSector.week(containing: CalendarDay(year: 2026, month: 11, day: 8)).wireValue == "2026-W45")
        #expect(TimeSector.week(containing: CalendarDay(year: 2026, month: 11, day: 9)).wireValue == "2026-W46")
        #expect(TimeSector.week(containing: CalendarDay(year: 2026, month: 10, day: 28)).wireValue == "2026-W44")
    }

    @Test("Carry-over is worked out from today and the first day of the week")
    func carryOver() throws {
        let w44 = try #require(TimeSector(wireValue: "2026-W44"))
        // openspec time-sectors, "Monday week": Wednesday 2026-10-28, W44 is this week.
        #expect(!w44.isCarriedOver(today: CalendarDay(year: 2026, month: 10, day: 28)))
        // "Sunday week on a Sunday": weeks start on Sunday, Sunday 2026-11-01 is in W45, so
        // W44 is carried over …
        let sunday = CalendarDay(year: 2026, month: 11, day: 1)
        #expect(w44.isCarriedOver(today: sunday, firstWeekday: 1))
        // … while with Monday weeks that Sunday is still in W44.
        #expect(!w44.isCarriedOver(today: sunday, firstWeekday: 2))
        // "A week ends offline": Monday 2026-11-02 with Monday weeks.
        #expect(w44.isCarriedOver(today: CalendarDay(year: 2026, month: 11, day: 2)))
        // Saturday weeks: Saturday 2026-10-31 starts the week whose Monday is 2 November.
        #expect(w44.isCarriedOver(today: CalendarDay(year: 2026, month: 10, day: 31), firstWeekday: 7))
        #expect(!w44.isCarriedOver(today: CalendarDay(year: 2026, month: 10, day: 30), firstWeekday: 7))

        let march = try #require(TimeSector(wireValue: "2026-03"))
        #expect(!march.isCarriedOver(today: today))
        #expect(march.isCarriedOver(today: CalendarDay(year: 2026, month: 4, day: 1)))
        let q4 = try #require(TimeSector(wireValue: "2025-Q4"))
        #expect(q4.isCarriedOver(today: today))
        #expect(!(try #require(TimeSector(wireValue: "2026-Q2"))).isCarriedOver(today: today))
        // Across years.
        #expect((try #require(TimeSector(wireValue: "2026-W53"))).isCarriedOver(today: CalendarDay(year: 2027, month: 1, day: 4)))
        #expect(!(try #require(TimeSector(wireValue: "2026-W53"))).isCarriedOver(today: CalendarDay(year: 2027, month: 1, day: 3)))
    }

    @Test("A sector without a due date takes a task out of the Inbox and Anytime; a readable one or not")
    func inboxAndAnytime() {
        let plain = task("plain")
        #expect(plain.isInInbox && plain.isInAnytime)
        for value in ["2026-W11", "2026-03", "2026-Q1", "2027-H1"] {
            let planned = task("planned", sector: value)
            #expect(!planned.isInInbox, "\(value)")
            #expect(!planned.isInAnytime, "\(value)")
        }
        // A project keeps a task out of the Inbox, not out of Anytime.
        #expect(task("p", project: "p").isInAnytime)
        // A deadline alone keeps a task in the Inbox but out of Anytime.
        let deadline = task("d", deadline: today.adding(days: 3))
        #expect(deadline.isInInbox && !deadline.isInAnytime)
        // Any date or start keeps it out of Anytime.
        #expect(!task("due", due: .allDay(today)).isInAnytime)
        #expect(!task("someday", start: .someday).isInAnytime)
        #expect(!task("deferred", start: .date(today.adding(days: 2))).isInAnytime)
        var done = task("done")
        done.completedAt = now
        #expect(!done.isInAnytime)
    }

    @Test("A sector is never overdue and is in Today only when its deadline is")
    func sectorToday() {
        let d = today
        let thisWeek = "2026-W11"
        let carried = "2025-Q4"
        #expect(TodayBucketing.todayGroup(for: task("planned", sector: thisWeek), now: now, calendar: berlin) == nil)
        #expect(TodayBucketing.todayGroup(for: task("carried", sector: carried), now: now, calendar: berlin) == nil)
        #expect(
            TodayBucketing.todayGroup(for: task("deadline", deadline: d, sector: carried), now: now, calendar: berlin)
                == .today)
        #expect(
            TodayBucketing.upcomingDay(for: task("later", deadline: d.adding(days: 3), sector: thisWeek), now: now,
                calendar: berlin) == d.adding(days: 3))
        #expect(TodayBucketing.upcomingDay(for: task("plain", sector: thisWeek), now: now, calendar: berlin) == nil)
        // "A task with both is placed by its `due`".
        let both = task("both", due: .allDay(d.adding(days: 2)), sector: carried)
        #expect(TodayBucketing.todayGroup(for: both, now: now, calendar: berlin) == nil)
        #expect(TodayBucketing.upcomingDay(for: both, now: now, calendar: berlin) == d.adding(days: 2))
        #expect(!both.isInInbox)
        let bothToday = task("both-today", due: .allDay(d), sector: thisWeek)
        #expect(TodayBucketing.todayGroup(for: bothToday, now: now, calendar: berlin) == .today)
        let bothPast = task("both-past", due: .allDay(d.adding(days: -1)), sector: thisWeek)
        #expect(TodayBucketing.todayGroup(for: bothPast, now: now, calendar: berlin) == .overdue)
    }

    @Test("The counts: a sector leaves the Inbox count and changes nothing else")
    func counts() {
        let tasks = [
            task("inbox"), task("planned", sector: "2026-W11"), task("project", project: "p"),
            task("project-planned", sector: "2026-03", project: "p"),
            task("deadline-today", deadline: today, sector: "2025-Q4"),
        ]
        let counts = OpenTaskCounts.counting(tasks, now: now, calendar: berlin)
        #expect(counts.inbox == 1)
        #expect(counts.count(for: "p") == 2)
        #expect(counts.today == 1 && counts.overdue == 0)
    }

    @Test("A task with a day part and a sector round-trips through Codable; older values decode")
    func codable() throws {
        let planned = task("t", dayPart: .afternoon, sector: "2026-Q2")
        let data = try JSONEncoder().encode(planned)
        #expect(try JSONDecoder().decode(TaskItem.self, from: data) == planned)
        let kept = task("t", sector: "2027-H1")
        #expect(try JSONDecoder().decode(TaskItem.self, from: try JSONEncoder().encode(kept)) == kept)
        // A value written before WP-27c has neither key.
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["dayPart"] = nil
        object["sector"] = nil
        let older = try JSONDecoder().decode(
            TaskItem.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(older.dayPart == nil && older.sector == nil)
    }
}
