import Foundation
import Testing

@testable import OpenTodoModel

/// Issue #166: the commands that set a part of the day and a time sector, the "one when at
/// a time" rule and the due order by part of the day. Each rule's upstream quote is on the
/// code it tests (Command.swift, DataSafety.swift, DayPartsAndSectors.swift); the scenario
/// names below are upstream's (openspec/specs/day-parts and time-sectors, v1.15.0).
@Suite("Day parts and time sectors: commands and due order")
struct DayPartSectorCommandTests {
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
        dayPart: DayPart? = nil, sector: String? = nil, position: Double = 0
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, deadline: deadline, start: start, evening: evening,
            dayPart: dayPart, sector: sector.flatMap(TimeSector.init(wireValue:)), createdAt: now,
            position: position)
    }

    private func changes(_ command: Command?) -> TaskChanges? {
        guard case let .update(_, _, changes)? = command else { return nil }
        return changes
    }

    private func week(_ number: Int, of year: Int = 2026) throws -> TimeSector.Period {
        try #require(TimeSector.Period(kind: .week, year: year, number: number))
    }

    // MARK: Part of the day

    @Test("Each part is written as the pair of day_part and evening, always both fields")
    func partPairs() throws {
        // "Morning: `morning`/false; Afternoon: `afternoon`/false; Evening: null/true; Any
        // time: null/false" (openspec day-parts, "Day part field").
        let pairs = ([.morning, .afternoon, .evening, nil] as [PartOfDay?]).map { part in
            let pair = PartOfDay.fields(part)
            return "\(pair.dayPart?.wireValue ?? "null")/\(pair.evening)"
        }
        #expect(pairs == ["morning/false", "afternoon/false", "null/true", "null/false"])

        let plain = task("t", due: .floating(today, hour: 14))
        let morning = try #require(changes(Command.setPartOfDay(plain, to: .morning)))
        #expect(
            morning
                == TaskChanges(
                    evening: FieldChange(old: false, new: false), dayPart: FieldChange(old: nil, new: .morning)))
        #expect(morning.due == nil, "Every other way of setting a part leaves the due time as it is")

        let parted = task("t", dayPart: .morning)
        #expect(
            changes(Command.setPartOfDay(parted, to: .evening))
                == TaskChanges(
                    evening: FieldChange(old: false, new: true), dayPart: FieldChange(old: .morning, new: nil)))
        #expect(
            changes(Command.setPartOfDay(parted, to: .afternoon))
                == TaskChanges(
                    evening: FieldChange(old: false, new: false), dayPart: FieldChange(old: .morning, new: .afternoon)))
        #expect(
            changes(Command.setPartOfDay(parted, to: nil))
                == TaskChanges(
                    evening: FieldChange(old: false, new: false), dayPart: FieldChange(old: .morning, new: nil)))
        let evening = task("t", evening: true)
        #expect(
            changes(Command.setPartOfDay(evening, to: nil))
                == TaskChanges(evening: FieldChange(old: true, new: false), dayPart: FieldChange(old: nil, new: nil)))
    }

    @Test("A task already in that part writes nothing; Evening over a stored part writes the pair")
    func samePart() {
        // "a task already in that part writes nothing" (web/src/lib/undoActions.ts).
        #expect(Command.setPartOfDay(task("t"), to: nil) == nil)
        #expect(Command.setPartOfDay(task("t", dayPart: .afternoon), to: .afternoon) == nil)
        #expect(Command.setPartOfDay(task("t", evening: true), to: .evening) == nil)
        // An older client set This Evening on a Morning task: it reads as Evening, but its
        // stored day_part is not the Evening pair's null, so setting Evening writes both.
        let older = task("t", evening: true, dayPart: .morning)
        #expect(
            changes(Command.setPartOfDay(older, to: .evening))
                == TaskChanges(
                    evening: FieldChange(old: true, new: true), dayPart: FieldChange(old: .morning, new: nil)))
    }

    @Test("Setting a part applies, undoes and redoes exactly")
    func partUndo() throws {
        let original = task("t", due: .floating(today, hour: 9), evening: true)
        let command = try #require(Command.setPartOfDay(original, to: .afternoon, id: "c"))
        let applied = try command.apply(to: original, at: now)
        #expect(applied.dayPart == .afternoon && !applied.evening && applied.partOfDay == .afternoon)
        #expect(applied.due == original.due)
        #expect(try command.inverse.apply(to: applied, at: now) == original)
        #expect(command.inverse.inverse == command)
    }

    @Test("Evening from the keyboard: a Morning task moves to This Evening, day_part null, its time kept")
    func eveningToggle() throws {
        // Scenarios "Evening from the keyboard" and "Shift+E keeps the time".
        let morning = task("t", due: .floating(today, hour: 9), dayPart: .morning)
        let command = try #require(Command.setEvening(morning, to: true))
        let moved = try command.apply(to: morning, at: now)
        #expect(moved.evening && moved.dayPart == nil && moved.partOfDay == .evening)
        #expect(moved.due == .floating(today, hour: 9))
        #expect(changes(command)?.dayPart != nil && changes(command)?.evening != nil)
        // Toggling off is Any time: the pair null/false.
        let off = try #require(Command.setEvening(moved, to: false))
        #expect(
            changes(off)
                == TaskChanges(evening: FieldChange(old: true, new: false), dayPart: FieldChange(old: nil, new: nil)))
        #expect(Command.setEvening(task("t"), to: false) == nil)
    }

    @Test("A part is a plain write on a series and an occurrence record")
    func partOnSeries() throws {
        var series = task("s", due: .allDay(today))
        series.serverFacts = TaskServerFacts(recurrence: "every day")
        let command = try #require(Command.setPartOfDay(series, to: .morning))
        #expect(series.unsupportedWrite(for: command) == nil)
        var record = task("r", due: .allDay(today))
        record.serverFacts = TaskServerFacts(seriesID: "s", occurrenceDate: today)
        #expect(record.unsupportedWrite(for: try #require(Command.setEvening(record, to: true))) == nil)
    }

    // MARK: Time sectors

    @Test("Sector replaces a fake date: due cleared in the same batch, deadline kept, one undo restores")
    func sectorReplacesDate() throws {
        // "a task due Monday with the deadline Friday is set to This week".
        let monday = CalendarDay(year: 2026, month: 3, day: 9)
        let friday = CalendarDay(year: 2026, month: 3, day: 13)
        let original = task("t", due: .allDay(monday), deadline: friday)
        let thisWeek = try week(11)
        let command = try #require(Command.setSector(original, to: thisWeek, id: "c"))
        #expect(
            changes(command)
                == TaskChanges(
                    due: FieldChange(old: .allDay(monday), new: nil),
                    sector: FieldChange(old: nil, new: TimeSector(thisWeek))))
        let planned = try command.apply(to: original, at: now)
        #expect(planned.sector?.wireValue == "2026-W11" && planned.due == nil && planned.deadline == friday)
        #expect(!planned.isInInbox)
        // "one Undo restores the due date and clears the sector".
        #expect(try command.inverse.apply(to: planned, at: now) == original)
        #expect(command.inverse.inverse == command)
    }

    @Test("Setting a sector clears the start, Someday, This Evening and the part; only fields that change")
    func sectorClearsTheOtherWhens() throws {
        let month = try #require(TimeSector.Period(kind: .month, year: 2026, number: 4))
        let full = task(
            "t", due: .floating(today, hour: 9), start: .date(today), evening: true, dayPart: .morning,
            sector: "2026-W11")
        let all = try #require(changes(Command.setSector(full, to: month)))
        #expect(
            all.sector == FieldChange(old: TimeSector(wireValue: "2026-W11"), new: TimeSector(wireValue: "2026-04")))
        #expect(all.due?.new == nil && all.due != nil)
        #expect(all.start == FieldChange(old: .date(today), new: nil))
        #expect(all.evening == FieldChange(old: true, new: false))
        #expect(all.dayPart == FieldChange(old: .morning, new: nil))

        let parked = task("p", start: .someday)
        #expect(
            changes(Command.setSector(parked, to: month))
                == TaskChanges(
                    start: FieldChange(old: .someday, new: nil), sector: FieldChange(old: nil, new: TimeSector(month))))
        // Nothing else to clear: the sector alone. The same sector: nothing.
        #expect(
            changes(Command.setSector(task("q"), to: month))
                == TaskChanges(sector: FieldChange(old: nil, new: TimeSector(month))))
        #expect(Command.setSector(task("q", sector: "2026-04"), to: month) == nil)
        // The same sector on a task that also holds a due date (written by the API): the
        // due date is cleared ("A task that holds both … SHALL be placed by its do-on date").
        let both = task("b", due: .allDay(today), sector: "2026-04")
        #expect(
            changes(Command.setSector(both, to: month)) == TaskChanges(due: FieldChange(old: .allDay(today), new: nil)))
    }

    @Test("Clearing a sector writes the sector alone")
    func clearSector() throws {
        let planned = task("t", deadline: today, sector: "2026-W11")
        #expect(
            changes(Command.setSector(planned, to: nil))
                == TaskChanges(sector: FieldChange(old: TimeSector(wireValue: "2026-W11"), new: nil)))
        #expect(Command.setSector(task("t"), to: nil) == nil)
        // A sector this client cannot read is cleared like any other, and undo writes it back.
        let unreadable = task("u", sector: "2027-H1")
        let command = try #require(Command.setSector(unreadable, to: nil))
        let cleared = try command.apply(to: unreadable, at: now)
        #expect(cleared.sector == nil && cleared.isInInbox)
        #expect(try command.inverse.apply(to: cleared, at: now).sector?.wireValue == "2027-H1")
    }

    @Test("Dating a sectored task: a due date, a start date or Someday clears the sector in the same update")
    func datingClearsSector() throws {
        // Scenario "Dating a sectored task": "the user gives a task with the sector This
        // week a do-on date of Wednesday … in one batch the due is Wednesday and the sector
        // is empty".
        let sectored = task("t", deadline: today.adding(days: 5), sector: "2026-W11")
        var edited = sectored
        edited.due = .allDay(today)
        let dated = try #require(changes(Command.update(sectored, to: edited)))
        #expect(dated.due == FieldChange(old: nil, new: .allDay(today)))
        #expect(dated.sector == FieldChange(old: TimeSector(wireValue: "2026-W11"), new: nil))
        #expect(dated.deadline == nil, "The deadline … SHALL be kept")
        let applied = try Command.update(sectored, to: edited, id: "c")!.apply(to: sectored, at: now)
        #expect(applied.sector == nil && applied.due == .allDay(today))

        #expect(changes(Command.setStart(sectored, to: .date(today)))?.sector?.new == nil)
        #expect(changes(Command.setStart(sectored, to: .date(today)))?.sector != nil)
        #expect(changes(Command.setStart(sectored, to: .someday))?.sector != nil)
        // Not dating: a deadline, This Evening, a part, clearing a due date or a start.
        #expect(changes(Command.setDeadline(sectored, to: today))?.sector == nil)
        #expect(changes(Command.setPartOfDay(sectored, to: .morning))?.sector == nil)
        let dueAndSector = task("b", due: .allDay(today), start: .date(today), sector: "2026-W11")
        var undated = dueAndSector
        undated.due = nil
        #expect(changes(Command.update(dueAndSector, to: undated))?.sector == nil)
        #expect(changes(Command.setStart(dueAndSector, to: nil))?.sector == nil)
        // A task without a sector gets no sector op.
        #expect(changes(Command.setStart(task("p"), to: .someday))?.sector == nil)
    }

    @Test("The rule is judged on the stored task, and an update that writes the sector itself is left alone")
    func resolvedOnStoredTask() throws {
        // A command built from a stale copy without the sector.
        let stale = task("t")
        let stored = task("t", sector: "2026-Q2")
        let command = try #require(Command.setStart(stale, to: .date(today), id: "c"))
        #expect(changes(command)?.sector == nil)
        let resolved = command.resolved(current: stored)
        #expect(changes(resolved)?.sector == FieldChange(old: TimeSector(wireValue: "2026-Q2"), new: nil))
        #expect(resolved.id == command.id)
        // Resolving twice changes nothing more; other commands are returned as they are.
        #expect(resolved.resolved(current: stored) == resolved)
        #expect(command.resolved(current: stale) == command)
        let complete = Command.complete(stored, at: now, id: "k")
        #expect(complete.resolved(current: stored) == complete)
        // Writing a sector and a due date together is "written exactly as sent".
        let both = Command.update(
            id: "b", taskID: "t",
            changes: TaskChanges(
                due: FieldChange(old: nil, new: .allDay(today)),
                sector: FieldChange(old: TimeSector(wireValue: "2026-Q2"), new: TimeSector(wireValue: "2026-Q3"))))
        #expect(both.resolved(current: stored) == both)
        // Someday and a sector: both rules apply to one command.
        let parkedAndSectored = task("t", start: .someday, sector: "2026-Q2")
        let dueCommand = Command.update(
            id: "d", taskID: "t", changes: TaskChanges(due: FieldChange(old: nil, new: .allDay(today))))
        let both2 = try #require(changes(dueCommand.resolved(current: parkedAndSectored)))
        #expect(both2.start == FieldChange(old: .someday, new: nil))
        #expect(both2.sector == FieldChange(old: TimeSector(wireValue: "2026-Q2"), new: nil))
    }

    @Test("A repeating task is never given a sector; its sector can be cleared")
    func repeatingTask() throws {
        var series = task("s", sector: "2026-W11")
        series.serverFacts = TaskServerFacts(recurrence: "every monday")
        #expect(!series.canPlanSector)
        let plan = try #require(Command.setSector(series, to: try week(12)))
        #expect(series.unsupportedWrite(for: plan) == .recurringSector)
        #expect(throws: CommandError.unsupported("s", .recurringSector)) { try plan.apply(to: series, at: now) }
        let clear = try #require(Command.setSector(series, to: nil))
        #expect(series.unsupportedWrite(for: clear) == nil)
        #expect(task("p").canPlanSector)
    }

    @Test("Periods are only those the server accepts")
    func periods() {
        // Scenario "Invalid values refused": 2026-W54, 2027-W53, 2026-13, 2026-Q5, 1999-Q1.
        #expect(TimeSector.Period(kind: .week, year: 2026, number: 54) == nil)
        #expect(TimeSector.Period(kind: .week, year: 2027, number: 53) == nil)
        #expect(TimeSector.Period(kind: .month, year: 2026, number: 13) == nil)
        #expect(TimeSector.Period(kind: .quarter, year: 2026, number: 5) == nil)
        #expect(TimeSector.Period(kind: .quarter, year: 1999, number: 1) == nil)
        // "Valid week 53": 2026 has 53 ISO weeks.
        #expect(TimeSector.Period(kind: .week, year: 2026, number: 53)?.wireValue == "2026-W53")
    }

    // MARK: Due order by part of the day

    @Test("Upcoming's Thursday: the untimed task, the 09:00 task, the Morning task, the Evening task")
    func upcomingThursday() {
        let thursday = CalendarDay(year: 2026, month: 3, day: 12)
        let tasks = [
            task("evening", due: .allDay(thursday), evening: true, position: 1),
            task("untimed", due: .allDay(thursday), position: 2),
            task("morning", due: .allDay(thursday), dayPart: .morning, position: 3),
            task("at-09", due: .floating(thursday, hour: 9), position: 4),
        ]
        let days = UpcomingGrouping.days(for: tasks, now: now, calendar: berlin)
        // "Day parts off: Upcoming orders Thursday's tasks by due date as before".
        #expect(days.map { $0.tasks.map(\.id) } == [["evening", "untimed", "morning", "at-09"]])
        let ordered = days.map { $0.orderedByDayPart(calendar: berlin) }
        #expect(ordered.map { $0.tasks.map(\.id) } == [["untimed", "at-09", "morning", "evening"]])
        #expect(ordered.map(\.day) == days.map(\.day))
    }

    @Test("Within a part: by time, then the untimed tasks, then (position, id); a stored part wins over the time")
    func withinAPart() {
        let d = CalendarDay(year: 2026, month: 3, day: 12)
        let tasks = [
            task("afternoon-untimed", due: .allDay(d), dayPart: .afternoon, position: 1),
            task("at-20-morning", due: .floating(d, hour: 20), dayPart: .morning, position: 2),
            task("at-14", due: .floating(d, hour: 14), position: 3),
            task("at-07", due: .floating(d, hour: 7), position: 4),
            task("morning-b", due: .allDay(d), dayPart: .morning, position: 6),
            task("morning-a", due: .allDay(d), dayPart: .morning, position: 5),
            task("at-19", due: .floating(d, hour: 19), position: 7),
            task("deadline-only", deadline: d, position: 0),
            task("next-day", due: .allDay(d.adding(days: 1)), position: 0),
        ]
        #expect(
            DayPartOrder.sortedByDue(tasks, calendar: berlin).map(\.id) == [
                "at-07", "at-20-morning", "morning-a", "morning-b", "at-14", "afternoon-untimed", "at-19",
                "next-day", "deadline-only",
            ])
    }

    @Test("Today and Earlier in the due order by part, each day apart; off leaves the buckets as they are")
    func todayAndEarlier() {
        let d = today
        let tasks = [
            task("evening", due: .allDay(d), evening: true, position: 1),
            task("at-16", due: .floating(d, hour: 16), position: 2),
            task("untimed", due: .allDay(d), position: 3),
            task("morning", due: .allDay(d), dayPart: .morning, position: 4),
            task("at-10", due: .floating(d, hour: 10), position: 5),
            task("yesterday-afternoon", due: .allDay(d.adding(days: -1)), dayPart: .afternoon, position: 6),
            task("yesterday-untimed", due: .allDay(d.adding(days: -1)), position: 7),
            task("yesterday-at-08", due: .floating(d.adding(days: -1), hour: 8), position: 8),
            task("two-days-evening", due: .allDay(d.adding(days: -2)), evening: true, position: 9),
            task("deadline-passed", deadline: d.adding(days: -3), position: 10),
        ]
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        #expect(buckets.today.map(\.id) == ["untimed", "morning", "at-10", "at-16"])
        #expect(buckets.evening.map(\.id) == ["evening"])
        #expect(
            buckets.overdue.map(\.id) == [
                "deadline-passed", "two-days-evening", "yesterday-afternoon", "yesterday-untimed", "yesterday-at-08",
            ])
        let ordered = buckets.orderedByDayPart(calendar: berlin)
        #expect(ordered.today.map(\.id) == ["untimed", "at-10", "morning", "at-16"])
        #expect(ordered.evening.map(\.id) == ["evening"])
        // Earlier, each day apart, by due date as upstream; overdue by its deadline alone last.
        #expect(
            ordered.overdue.map(\.id) == [
                "two-days-evening", "yesterday-untimed", "yesterday-at-08", "yesterday-afternoon", "deadline-passed",
            ])
        #expect(Set(ordered.all.map(\.id)) == Set(buckets.all.map(\.id)))
    }
}
