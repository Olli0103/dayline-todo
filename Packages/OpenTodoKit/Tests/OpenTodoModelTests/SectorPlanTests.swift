import Foundation
import Testing

@testable import OpenTodoModel

/// Issue #188: the relative names of a time sector and the planned list's groups
/// (``SectorPlan``). The cases follow upstream's scenarios (openspec time-sectors,
/// "Relative names and carry-over" and "Time sectors in the planning list") and the
/// situations upstream's shared vectors cover (web/src/lib/sectors.vectors.json v1.15.0:
/// Monday, Sunday and Saturday weeks, a week that ends, ISO week 53 and the turn of the
/// year, quarter boundaries). The vectors themselves are not copied (upstream is AGPL,
/// docs/design.md); the implementation was checked against all of them once, see the
/// pull request of issue #188.
@Suite("Time sectors: relative names and the planned list")
struct SectorPlanTests {
    private static let monday = 2
    private static let sunday = 1
    private static let saturday = 7

    private func day(_ year: Int, _ month: Int, _ day: Int) -> CalendarDay {
        CalendarDay(year: year, month: month, day: day)
    }

    private func sector(_ value: String) -> TimeSector {
        TimeSector(wireValue: value)!
    }

    private func task(
        _ id: String, sector: String?, due: Due? = nil, start: StartValue? = nil, completed: Bool = false,
        deleted: Bool = false, position: Double = 0
    ) -> TaskItem {
        let created = Date(timeIntervalSince1970: 0)
        return TaskItem(
            id: TaskID(id), title: id, due: due, start: start, sector: sector.flatMap(TimeSector.init(wireValue:)),
            completedAt: completed ? created : nil, deletedAt: deleted ? created : nil, createdAt: created,
            position: position)
    }

    /// The six relative words as their sectors on `today`.
    private func current(_ today: CalendarDay, _ firstWeekday: Int) -> [String] {
        TimeSector.RelativeName.allCases.map {
            TimeSector.period($0, today: today, firstWeekday: firstWeekday).wireValue
        }
    }

    // MARK: Relative names

    @Test("Monday week: on Wednesday 2026-10-28 This week is 2026-W44 (openspec scenario \"Monday week\")")
    func mondayWeek() {
        let today = day(2026, 10, 28)
        #expect(
            current(today, Self.monday) == ["2026-W44", "2026-W45", "2026-10", "2026-11", "2026-Q4", "2027-Q1"])
        #expect(sector("2026-W44").relativeName(today: today, firstWeekday: Self.monday) == .thisWeek)
        #expect(sector("2026-W45").relativeName(today: today, firstWeekday: Self.monday) == .nextWeek)
        #expect(sector("2026-11").relativeName(today: today, firstWeekday: Self.monday) == .nextMonth)
        #expect(sector("2027-Q1").relativeName(today: today, firstWeekday: Self.monday) == .nextQuarter)
        // Named by its own period, not a word: two weeks out, or a month of the next quarter.
        #expect(sector("2026-W46").relativeName(today: today, firstWeekday: Self.monday) == nil)
        #expect(sector("2027-01").relativeName(today: today, firstWeekday: Self.monday) == nil)
        // The same Wednesday with Sunday weeks: the week holding its Monday is still W44
        // (openspec scenario "Shared project, two week starts").
        #expect(current(today, Self.sunday).first == "2026-W44")
    }

    @Test("Sunday week on a Sunday: This week is 2026-W45 and W44 is carried over (openspec scenario)")
    func sundayWeek() {
        let sunday = day(2026, 11, 1)
        #expect(current(sunday, Self.sunday).prefix(2) == ["2026-W45", "2026-W46"])
        #expect(sector("2026-W44").isCarriedOver(today: sunday, firstWeekday: Self.sunday))
        #expect(sector("2026-W45").relativeName(today: sunday, firstWeekday: Self.sunday) == .thisWeek)
        // With Monday weeks the same Sunday still ends W44.
        #expect(current(sunday, Self.monday).prefix(2) == ["2026-W44", "2026-W45"])
        // Monday 2 November: W44 has ended (openspec scenario "A week ends offline").
        #expect(sector("2026-W44").isCarriedOver(today: day(2026, 11, 2), firstWeekday: Self.monday))
    }

    @Test("Saturday week: the week that starts on Saturday holds the Monday two days later")
    func saturdayWeek() {
        #expect(current(day(2026, 10, 31), Self.saturday).prefix(2) == ["2026-W45", "2026-W46"])
        #expect(current(day(2026, 10, 30), Self.saturday).prefix(2) == ["2026-W44", "2026-W45"])
    }

    @Test("The turn of the year: ISO week 53, then week 1 of the next ISO year")
    func turnOfTheYear() {
        #expect(
            current(day(2026, 12, 31), Self.monday) == [
                "2026-W53", "2027-W01", "2026-12", "2027-01", "2026-Q4", "2027-Q1",
            ])
        // 1 January 2027 is still in ISO week 53 of 2026; months and quarters are the
        // calendar's.
        #expect(
            current(day(2027, 1, 1), Self.monday) == [
                "2026-W53", "2027-W01", "2027-01", "2027-02", "2027-Q1", "2027-Q2",
            ])
        #expect(current(day(2027, 1, 3), Self.sunday).prefix(2) == ["2027-W01", "2027-W02"])
        #expect(current(day(2020, 12, 31), Self.monday).prefix(2) == ["2020-W53", "2021-W01"])
        #expect(current(day(2021, 1, 3), Self.sunday).prefix(2) == ["2021-W01", "2021-W02"])
    }

    @Test("The period after: week 52 or 53, December and Q4 roll over")
    func nextPeriod() {
        func next(_ value: String) -> String? { TimeSector.Period(wireValue: value)?.next.wireValue }
        #expect(next("2026-W52") == "2026-W53")
        #expect(next("2026-W53") == "2027-W01")
        #expect(next("2027-W52") == "2028-W01")
        #expect(next("2026-W09") == "2026-W10")
        #expect(next("2026-11") == "2026-12")
        #expect(next("2026-12") == "2027-01")
        #expect(next("2026-Q3") == "2026-Q4")
        #expect(next("2026-Q4") == "2027-Q1")
    }

    @Test("A value this client cannot read has no name and no group")
    func unreadable() {
        let today = day(2026, 10, 28)
        let value = sector("2027-H1")
        #expect(value.relativeName(today: today) == nil)
        #expect(value.plannedGroup(today: today) == nil)
    }

    // MARK: Groups

    @Test("Groups on Wednesday 2026-10-28 with Monday weeks", arguments: [
        ("2026-W39", SectorPlan.Group.carriedOver), ("2026-W43", .carriedOver), ("2026-09", .carriedOver),
        ("2026-Q3", .carriedOver), ("2026-W44", .thisWeek), ("2026-W45", .nextWeek), ("2026-10", .thisMonth),
        // A week two weeks out starts in November: Next month.
        ("2026-W46", .nextMonth), ("2026-W49", .nextMonth), ("2026-11", .nextMonth),
        // December is in this quarter, and so are its weeks.
        ("2026-W50", .thisQuarter), ("2026-W53", .thisQuarter), ("2026-12", .thisQuarter),
        ("2026-Q4", .thisQuarter), ("2027-W01", .nextQuarter), ("2027-01", .nextQuarter),
        ("2027-03", .nextQuarter), ("2027-Q1", .nextQuarter), ("2027-W14", .later), ("2027-04", .later),
        ("2027-Q2", .later), ("2030-Q1", .later),
    ])
    func groups(value: String, group: SectorPlan.Group) {
        #expect(sector(value).plannedGroup(today: day(2026, 10, 28), firstWeekday: Self.monday) == group)
    }

    @Test("Groups near the end of a month and a quarter")
    func boundaries() {
        // Wednesday 30 September 2026: the week of 12 October is in Next month, October in
        // Next month, and the fourth quarter is Next quarter.
        let september = day(2026, 9, 30)
        #expect(sector("2026-W41").plannedGroup(today: september) == .nextWeek)
        #expect(sector("2026-W42").plannedGroup(today: september) == .nextMonth)
        #expect(sector("2026-10").plannedGroup(today: september) == .nextMonth)
        #expect(sector("2026-Q4").plannedGroup(today: september) == .nextQuarter)
        // Thursday 1 October: week 40 began in September but is This week, never carried.
        let october = day(2026, 10, 1)
        #expect(sector("2026-W40").plannedGroup(today: october) == .thisWeek)
        #expect(sector("2026-09").plannedGroup(today: october) == .carriedOver)
        #expect(sector("2026-Q3").plannedGroup(today: october) == .carriedOver)
        // Tuesday 15 December: the last week of the year is in This month, the first of the
        // next year in Next month (January), February in Next quarter.
        let december = day(2026, 12, 15)
        #expect(sector("2026-W52").plannedGroup(today: december) == .nextWeek)
        #expect(sector("2026-W53").plannedGroup(today: december) == .thisMonth)
        #expect(sector("2027-W01").plannedGroup(today: december) == .nextMonth)
        #expect(sector("2027-01").plannedGroup(today: december) == .nextMonth)
        #expect(sector("2027-02").plannedGroup(today: december) == .nextQuarter)
        #expect(sector("2027-Q2").plannedGroup(today: december) == .later)
    }

    @Test("The week start moves This week, never the stored value")
    func weekStartMovesGroups() {
        let sunday = day(2026, 11, 1)
        #expect(sector("2026-W44").plannedGroup(today: sunday, firstWeekday: Self.monday) == .thisWeek)
        #expect(sector("2026-W44").plannedGroup(today: sunday, firstWeekday: Self.sunday) == .carriedOver)
        #expect(sector("2026-W45").plannedGroup(today: sunday, firstWeekday: Self.sunday) == .thisWeek)
        #expect(sector("2026-W46").plannedGroup(today: sunday, firstWeekday: Self.sunday) == .nextWeek)
    }

    // MARK: The planned list

    @Test("Only open tasks with a sector and no due date are planned")
    func plannedTasks() {
        let today = day(2026, 10, 28)
        #expect(SectorPlan.isPlanned(task("a", sector: "2026-W44")))
        #expect(!SectorPlan.isPlanned(task("no-sector", sector: nil)))
        // "A task that holds both a do-on date and a sector … SHALL be placed by its do-on date".
        #expect(!SectorPlan.isPlanned(task("dated", sector: "2026-W44", due: .allDay(today.adding(days: 2)))))
        #expect(!SectorPlan.isPlanned(task("done", sector: "2026-W44", completed: true)))
        #expect(!SectorPlan.isPlanned(task("deleted", sector: "2026-W44", deleted: true)))
        // A start does not make it unplanned; it makes it wait.
        #expect(SectorPlan.isPlanned(task("someday", sector: "2026-W44", start: .someday)))
    }

    @Test("Groups in order, empty ones left out, each task once by its own sector")
    func groupedList() {
        let today = day(2026, 10, 28)
        let tasks = [
            task("later-q", sector: "2027-Q2", position: 1),
            task("this-week-b", sector: "2026-W44", position: 5),
            task("carried-month", sector: "2026-09", position: 2),
            task("this-week-a", sector: "2026-W44", position: 3),
            task("next-month-week", sector: "2026-W47", position: 1),
            task("next-month", sector: "2026-11", position: 0),
            task("carried-week", sector: "2026-W43", position: 9),
            task("unreadable", sector: "2027-H1", position: 0),
            task("dated", sector: "2026-W44", due: .allDay(today.adding(days: 1))),
            task("done", sector: "2026-W44", completed: true),
            task("plain", sector: nil),
        ]
        let groups = SectorPlan.groups(for: tasks, today: today, firstWeekday: Self.monday)
        #expect(groups.map(\.group) == [.carriedOver, .thisWeek, .nextMonth, .later])
        // Carried over: by period (September starts before week 43), then position.
        #expect(groups[0].tasks.map(\.id.rawValue) == ["carried-month", "carried-week"])
        #expect(groups[1].tasks.map(\.id.rawValue) == ["this-week-a", "this-week-b"])
        // 1 November (the month) before week 47 (16 November).
        #expect(groups[2].tasks.map(\.id.rawValue) == ["next-month", "next-month-week"])
        // Later: readable periods first; a value this client cannot read last, not dropped.
        #expect(groups[3].tasks.map(\.id.rawValue) == ["later-q", "unreadable"])
        #expect(groups.flatMap(\.waiting).isEmpty)
    }

    @Test("A week before a month before a quarter that start the same day")
    func sameFirstDay() {
        // Monday 1 January 2029 starts ISO week 1, January and the first quarter.
        let tasks = [
            task("quarter", sector: "2029-Q1"), task("month", sector: "2029-01"), task("week", sector: "2029-W01"),
        ]
        let groups = SectorPlan.groups(for: tasks, today: day(2026, 10, 28))
        #expect(groups.map(\.group) == [.later])
        #expect(groups[0].tasks.map(\.id.rawValue) == ["week", "month", "quarter"])
    }

    @Test("Someday and deferred tasks are counted as waiting, not listed")
    func waiting() {
        let today = day(2026, 10, 28)
        let tasks = [
            task("available", sector: "2026-W44"),
            task("someday", sector: "2026-W44", start: .someday, position: 1),
            task("deferred", sector: "2026-W44", start: .date(today.adding(days: 1)), position: 2),
            task("started", sector: "2026-W44", start: .date(today), position: 3),
            task("waiting-next-week", sector: "2026-W45", start: .someday),
        ]
        let groups = SectorPlan.groups(for: tasks, today: today)
        #expect(groups.map(\.group) == [.thisWeek, .nextWeek])
        #expect(groups[0].tasks.map(\.id.rawValue) == ["available", "started"])
        #expect(groups[0].waiting.map(\.id.rawValue) == ["someday", "deferred"])
        // A group with only waiting tasks is still shown, with no available task.
        #expect(groups[1].tasks.isEmpty)
        #expect(groups[1].waiting.map(\.id.rawValue) == ["waiting-next-week"])
    }

    @Test("Group order and names follow upstream's groups")
    func groupOrder() {
        #expect(
            SectorPlan.Group.allCases.map(\.rawValue) == [
                "carried", "this-week", "next-week", "this-month", "next-month", "this-quarter", "next-quarter", "later",
            ])
        #expect(SectorPlan.Group.carriedOver.relativeName == nil)
        #expect(SectorPlan.Group.later.relativeName == nil)
        #expect(SectorPlan.Group.nextQuarter.relativeName == .nextQuarter)
    }
}
