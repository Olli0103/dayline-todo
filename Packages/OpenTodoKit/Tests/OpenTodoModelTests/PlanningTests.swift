import Foundation
import Testing
@testable import OpenTodoModel

// WP-27b (issue #85): the planning fields `deadline`, `start` and `evening`, and every
// rule of server-contract.md §6 "Today bucketing" (and the Inbox and Upcoming rules) that
// involves them. Upstream sources: docs/today-and-upcoming.md and
// docs/deadlines-and-start-dates.md, v1.15.0.

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

private func instant(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso)!
}

/// 11 March 2026, 11:00 in Berlin.
private let now = instant("2026-03-11T10:00:00Z")
private let berlin = calendar("Europe/Berlin")
private let today = CalendarDay(year: 2026, month: 3, day: 11)

private func plan(
    _ id: String, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, evening: Bool = false,
    project: ProjectID? = nil, position: Double = 0, completed: Bool = false, deleted: Bool = false
) -> TaskItem {
    TaskItem(
        id: TaskID(id), title: id, due: due, deadline: deadline, start: start, evening: evening,
        completedAt: completed ? now : nil, deletedAt: deleted ? now : nil, projectID: project,
        createdAt: instant("2026-01-01T00:00:00Z"), position: position)
}

private func group(_ task: TaskItem, at date: Date = now, in calendar: Calendar = berlin) -> TodayGroup? {
    TodayBucketing.todayGroup(for: task, now: date, calendar: calendar)
}

private func upcoming(_ task: TaskItem, at date: Date = now, in calendar: Calendar = berlin) -> CalendarDay? {
    TodayBucketing.upcomingDay(for: task, now: date, calendar: calendar)
}

@Suite("Planning fields: wire values")
struct StartValueTests {
    @Test("Start parses someday and existing dates, nothing else")
    func wireValues() {
        #expect(StartValue(wireValue: "someday") == .someday)
        #expect(StartValue(wireValue: "2026-03-20") == .date(CalendarDay(year: 2026, month: 3, day: 20)))
        for invalid in ["", "Someday", "anytime", "2026-02-30", "2026-3-20", "2026-03-20T10:00"] {
            #expect(StartValue(wireValue: invalid) == nil, "\(invalid)")
        }
        #expect(StartValue.someday.wireValue == "someday")
        #expect(StartValue.date(today).wireValue == "2026-03-11")
        #expect(StartValue.date(today).day == today && StartValue.someday.day == nil)
        #expect(StartValue.someday.isSomeday && !StartValue.date(today).isSomeday)
    }

    @Test("Start, deadline and evening encode as the wire values and round-trip")
    func codable() throws {
        #expect(String(decoding: try JSONEncoder().encode(StartValue.someday), as: UTF8.self) == #""someday""#)
        #expect(String(decoding: try JSONEncoder().encode(StartValue.date(today)), as: UTF8.self) == #""2026-03-11""#)
        #expect(try JSONDecoder().decode(StartValue?.self, from: Data("null".utf8)) == nil)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(StartValue.self, from: Data(#""later""#.utf8)) }
        let task = plan("t", deadline: today, start: .someday, evening: true)
        #expect(try JSONDecoder().decode(TaskItem.self, from: JSONEncoder().encode(task)) == task)
    }

    @Test("Defaults: no deadline, no start, not This Evening")
    func defaults() {
        let task = TaskItem(id: "t", title: "T", createdAt: now)
        #expect(task.deadline == nil && task.start == nil && !task.evening)
        #expect(!task.isSomeday && !task.isDeferred(today: today) && !task.hasStarted(today: today))
    }

    @Test("Deferred means a start date after today; started means today or earlier")
    func deferredAndStarted() {
        let later = plan("later", start: .date(today.adding(days: 1)))
        let onDay = plan("on-day", start: .date(today))
        let earlier = plan("earlier", start: .date(today.adding(days: -3)))
        #expect(later.isDeferred(today: today) && !later.hasStarted(today: today))
        #expect(!onDay.isDeferred(today: today) && onDay.hasStarted(today: today))
        #expect(!earlier.isDeferred(today: today) && earlier.hasStarted(today: today))
        let parked = plan("parked", start: .someday)
        #expect(parked.isSomeday && !parked.isDeferred(today: today) && !parked.hasStarted(today: today))
    }
}

@Suite("Planning fields: Inbox")
struct PlanningInboxTests {
    @Test("A due date, a start date or Someday takes a task out of the Inbox; a deadline alone does not")
    func inbox() {
        // "The Inbox holds tasks with no project and no plan. A due date, a start date or
        // Someday takes a task out; clear it and the task comes back. … A deadline alone
        // doesn't."
        #expect(plan("plain").isInInbox)
        #expect(plan("deadline", deadline: today.adding(days: 3)).isInInbox)
        #expect(plan("evening", evening: true).isInInbox)
        #expect(!plan("due", due: .allDay(today)).isInInbox)
        #expect(!plan("start", start: .date(today.adding(days: 2))).isInInbox)
        #expect(!plan("started", start: .date(today.adding(days: -2))).isInInbox)
        #expect(!plan("someday", start: .someday).isInInbox)
        #expect(!plan("project", project: "p").isInInbox)
        // Clearing the start brings it back.
        var parked = plan("parked", start: .someday)
        parked.start = nil
        #expect(parked.isInInbox)
    }
}

@Suite("Planning fields: Today")
struct PlanningTodayTests {
    @Test("A deadline today brings a task in, without a due date or when planned later")
    func deadlineToday() {
        // "a task whose deadline is today shows up even if it has no due date or is planned
        // for later."
        #expect(group(plan("no-due", deadline: today)) == .today)
        #expect(group(plan("later", due: .allDay(today.adding(days: 4)), deadline: today)) == .today)
        #expect(group(plan("tomorrow", deadline: today.adding(days: 1))) == nil)
    }

    @Test("A passed deadline goes to Overdue unless the task is planned for today")
    func passedDeadline() {
        // "If the deadline has already passed and the task isn't planned for today, it sits
        // under Earlier."
        #expect(group(plan("no-due", deadline: today.adding(days: -1))) == .overdue)
        #expect(group(plan("later", due: .allDay(today.adding(days: 2)), deadline: today.adding(days: -5))) == .overdue)
        #expect(group(plan("today", due: .floating(today, hour: 9), deadline: today.adding(days: -1))) == .today)
        // A due date before today is Overdue whatever the deadline says.
        #expect(group(plan("old", due: .allDay(today.adding(days: -2)), deadline: today.adding(days: 3))) == .overdue)
    }

    @Test("A started task without a due date is in Today until it gets a date or is deferred again")
    func started() {
        // "A task whose start date has come shows up in Today too, with a Started chip, and
        // stays until you complete it, give it a date or defer it again."
        #expect(group(plan("on-day", start: .date(today))) == .today)
        #expect(group(plan("earlier", start: .date(today.adding(days: -10)), project: "p")) == .today)
        #expect(group(plan("dated-later", due: .allDay(today.adding(days: 3)), start: .date(today))) == nil)
        #expect(group(plan("dated-today", due: .allDay(today), start: .date(today.adding(days: -1)))) == .today)
        #expect(group(plan("deferred-again", start: .date(today.adding(days: 1)))) == nil)
        #expect(group(plan("done", start: .date(today), completed: true)) == nil)
        #expect(group(plan("deleted", start: .date(today), deleted: true)) == nil)
    }

    @Test("Deferred and parked tasks stay out of Today unless a due date or deadline has come")
    func deferredAndParked() {
        // "Deferred and parked tasks stay out of Today, unless their due date or deadline
        // has come: a hard date always wins."
        let later = StartValue.date(today.adding(days: 5))
        for start in [later, StartValue.someday] {
            #expect(group(plan("plain", start: start)) == nil)
            #expect(group(plan("due-later", due: .allDay(today.adding(days: 1)), start: start)) == nil)
            #expect(group(plan("deadline-later", deadline: today.adding(days: 1), start: start)) == nil)
            #expect(group(plan("due-today", due: .allDay(today), start: start)) == .today)
            #expect(group(plan("deadline-today", deadline: today, start: start)) == .today)
            #expect(group(plan("due-past", due: .allDay(today.adding(days: -1)), start: start)) == .overdue)
            #expect(group(plan("deadline-past", deadline: today.adding(days: -1), start: start)) == .overdue)
        }
    }

    @Test("This Evening is its own group below the day; Overdue stays Overdue")
    func evening() {
        // "This Evening tasks get their own group below the day's tasks"; evening "says
        // nothing about the time".
        #expect(group(plan("due-today", due: .floating(today, hour: 8), evening: true)) == .evening)
        #expect(group(plan("deadline-today", deadline: today, evening: true)) == .evening)
        #expect(group(plan("started", start: .date(today), evening: true)) == .evening)
        #expect(group(plan("overdue", due: .allDay(today.adding(days: -1)), evening: true)) == .overdue)
        #expect(group(plan("tomorrow", due: .allDay(today.adding(days: 1)), evening: true)) == nil)
        #expect(group(plan("undated", evening: true)) == nil)

        let tasks = [
            plan("evening-timed", due: .floating(today, hour: 7), evening: true, position: 1),
            plan("day", due: .allDay(today), position: 2),
            plan("evening-all-day", due: .allDay(today), evening: true, position: 3),
            plan("evening-deadline", deadline: today, evening: true, position: 0),
            plan("day-deadline", deadline: today, position: 4),
            plan("day-started", start: .date(today), position: 3),
        ]
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        #expect(buckets.today.map(\.id.rawValue) == ["day", "day-started", "day-deadline"])
        #expect(buckets.evening.map(\.id.rawValue) == ["evening-all-day", "evening-timed", "evening-deadline"])
        #expect(buckets.overdue.isEmpty)
        #expect(buckets.count == 6)
        #expect(buckets.all.map(\.id.rawValue) == (buckets.today + buckets.evening).map(\.id.rawValue))
        #expect(TodayBucketing.bucket(for: tasks[0], now: now, calendar: berlin) == .today)
    }

    @Test("Overdue is ordered by the day the task became overdue: its due date, else its deadline")
    func overdueOrder() {
        let tasks = [
            plan("due-yesterday-17", due: .floating(today.adding(days: -1), hour: 17), position: 1),
            plan(
                "deadline-yesterday", due: .allDay(today.adding(days: 2)), deadline: today.adding(days: -1), position: 2
            ),
            plan("deadline-week", deadline: today.adding(days: -7), position: 3),
            plan("due-three", due: .allDay(today.adding(days: -3)), position: 4),
        ]
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        #expect(
            buckets.overdue.map(\.id.rawValue)
                == ["deadline-week", "due-three", "deadline-yesterday", "due-yesterday-17"])
        #expect(TodayBucketing.daysPastDeadline(today.adding(days: -7), now: now, calendar: berlin) == 7)
        #expect(TodayBucketing.daysPastDeadline(today.adding(days: 2), now: now, calendar: berlin) == 0)
    }

    @Test("Deadlines and start dates are floating: the viewer's calendar day decides, the zone does not")
    func floatingDates() {
        // 11 March 23:30 in Berlin is already 12 March in Tokyo.
        let lateBerlin = instant("2026-03-11T22:30:00Z")
        let task = plan("deadline", deadline: today)
        #expect(group(task, at: lateBerlin, in: berlin) == .today)
        #expect(group(task, at: lateBerlin, in: calendar("Asia/Tokyo")) == .overdue)
        let starting = plan("start", start: .date(today.adding(days: 1)))
        #expect(group(starting, at: lateBerlin, in: berlin) == nil)
        #expect(group(starting, at: lateBerlin, in: calendar("Asia/Tokyo")) == .today)
        // At midnight the deadline of today becomes a passed one.
        #expect(group(task, at: instant("2026-03-11T23:00:30Z"), in: berlin) == .overdue)
    }

    @Test("A zoned due converted into today wins over a deferral")
    func zonedHardDate() {
        // 12 March 06:00 Tokyo = 11 March 22:00 Berlin: due today for a Berlin user.
        let due = Due.zoned(today.adding(days: 1), hour: 6, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        let task = plan("tokyo", due: due, start: .someday)
        #expect(group(task) == .today)
        #expect(group(task, in: calendar("Asia/Tokyo")) == nil)
    }

    @Test("Buckets decode without This Evening (written before WP-27b)")
    func bucketsDecodeWithoutEvening() throws {
        let old = #"{"overdue":[],"today":[]}"#
        #expect(try JSONDecoder().decode(TodayBuckets.self, from: Data(old.utf8)) == TodayBuckets())
        let buckets = TodayBuckets(evening: [plan("e", due: .allDay(today), evening: true)])
        #expect(try JSONDecoder().decode(TodayBuckets.self, from: JSONEncoder().encode(buckets)) == buckets)
        #expect(!buckets.isEmpty && buckets.count == 1)
    }
}

@Suite("Planning fields: Upcoming")
struct PlanningUpcomingTests {
    private func outline(_ days: [UpcomingDay]) -> [String] {
        days.map { "\($0.day): " + $0.tasks.map(\.id.rawValue).joined(separator: " ") }
    }

    @Test("A deadline-only task is listed on its deadline day, after the tasks due that day")
    func deadlineOnly() {
        let day = today.adding(days: 3)
        let tasks = [
            plan("deadline-only", deadline: day, position: 0),
            plan("due-timed", due: .floating(day, hour: 9), position: 5),
            plan("due-all-day", due: .allDay(day), position: 9),
            plan("both", due: .allDay(today.adding(days: 1)), deadline: day, position: 1),
        ]
        #expect(
            outline(UpcomingGrouping.days(for: tasks, now: now, calendar: berlin)) == [
                "2026-03-12: both",
                "2026-03-14: due-all-day due-timed deadline-only",
            ])
        #expect(upcoming(plan("passed", deadline: today.adding(days: -1))) == nil)
        #expect(upcoming(plan("today", deadline: today)) == nil)
    }

    @Test("A task in Today because of its deadline is still listed on its due day")
    func todayAndUpcoming() {
        let task = plan("both", due: .allDay(today.adding(days: 2)), deadline: today)
        #expect(group(task) == .today)
        #expect(upcoming(task) == today.adding(days: 2))
        let passed = plan("passed", due: .allDay(today.adding(days: 2)), deadline: today.adding(days: -1))
        #expect(group(passed) == .overdue)
        #expect(upcoming(passed) == today.adding(days: 2))
        // The Today bucket wins in the single-bucket view.
        #expect(TodayBucketing.bucket(for: task, now: now, calendar: berlin) == .today)
        #expect(
            TodayBucketing.bucket(for: plan("later", deadline: today.adding(days: 2)), now: now, calendar: berlin)
                == .upcoming)
    }

    @Test("Deferred and parked tasks are left out, except a deferred one without project or due date")
    func deferredAndParked() {
        // "Deferred and parked tasks are left out until they start, except one without a
        // project or due date, listed under its start day."
        let start = today.adding(days: 4)
        #expect(upcoming(plan("inbox-like", start: .date(start))) == start)
        #expect(upcoming(plan("with-deadline", deadline: today.adding(days: 9), start: .date(start))) == start)
        #expect(upcoming(plan("with-project", start: .date(start), project: "p")) == nil)
        #expect(upcoming(plan("with-due", due: .allDay(today.adding(days: 6)), start: .date(start))) == nil)
        #expect(upcoming(plan("parked", start: .someday)) == nil)
        #expect(upcoming(plan("parked-due", due: .allDay(today.adding(days: 6)), start: .someday)) == nil)
        #expect(upcoming(plan("parked-deadline", deadline: today.adding(days: 6), start: .someday)) == nil)
        // Once started, the due date lists it again.
        #expect(
            upcoming(plan("started", due: .allDay(today.adding(days: 6)), start: .date(today))) == today.adding(days: 6)
        )
        #expect(upcoming(plan("started-undated", start: .date(today))) == nil)
        #expect(upcoming(plan("done", deadline: today.adding(days: 2), completed: true)) == nil)
    }

    @Test("Upcoming and Today agree with the bucket of every task")
    func bucketConsistency() {
        let tasks = [
            plan("a", deadline: today.adding(days: 2)), plan("b", start: .date(today.adding(days: 2))),
            plan("c", start: .someday), plan("d", due: .allDay(today), evening: true),
            plan("e", due: .allDay(today.adding(days: 1)), deadline: today),
        ]
        let days = UpcomingGrouping.days(for: tasks, now: now, calendar: berlin)
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        #expect(Set(days.flatMap(\.tasks).map(\.id)) == ["a", "b", "e"])
        #expect(Set(buckets.all.map(\.id)) == ["d", "e"])
    }
}

@Suite("Planning fields: counts")
struct PlanningCountsTests {
    @Test("Counts follow the Inbox and Today rules with deadlines, start dates, Someday and This Evening")
    func counts() {
        let tasks = [
            plan("inbox-deadline", deadline: today.adding(days: 3)),
            plan("parked", start: .someday),
            plan("deferred", start: .date(today.adding(days: 2))),
            plan("started", start: .date(today.adding(days: -1)), project: "p"),
            plan("deadline-today", deadline: today, project: "p"),
            plan("deadline-passed", deadline: today.adding(days: -2), project: "p"),
            plan("evening", due: .allDay(today), evening: true),
            plan("parked-due-today", due: .allDay(today), start: .someday, project: "q"),
            plan("deferred-project", start: .date(today.adding(days: 2)), project: "q"),
            plan("parked-done", start: .someday, completed: true),
        ]
        let counts = OpenTaskCounts.counting(tasks, now: now, calendar: berlin)
        #expect(counts.inbox == 1)
        #expect(counts.today == 5)
        #expect(counts.overdue == 1)
        // A project counts every open task its screen lists, deferred and Someday ones
        // included (issue #152): p counts the started task and both deadline tasks; q
        // counts its parked and its deferred task.
        #expect(counts.projects == ["p": 3, "q": 2])
        #expect(counts.projects["p"] == tasks.filter { $0.projectID == "p" && !$0.isCompleted }.count)
        #expect(counts.projects["q"] == tasks.filter { $0.projectID == "q" && !$0.isCompleted }.count)
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        #expect(counts.today == buckets.count)
        #expect(counts.overdue == buckets.overdue.count)
        #expect(counts.inbox == tasks.filter { !$0.isCompleted && $0.isInInbox }.count)
    }
}

@Suite("Planning fields: commands and undo")
struct PlanningCommandTests {
    let task = TaskItem(id: "t", title: "Report", createdAt: now)

    @Test("Each planning command changes one field, and its inverse restores it", arguments: [0, 1, 2, 3, 4, 5])
    func inverse(case index: Int) throws {
        var base = task
        base.deadline = today
        let commands: [Command?] = [
            .setDeadline(task, to: today.adding(days: 3), id: "c"),
            .setDeadline(base, to: nil, id: "c"),
            .setStart(task, to: .someday, id: "c"),
            .setStart(task, to: .date(today.adding(days: 2)), id: "c"),
            .setEvening(task, to: true, id: "c"),
            .setEvening(task, to: true, id: "c").map { _ in .setEvening(Self.evening(task), to: false, id: "c")! },
        ]
        let command = try #require(commands[index])
        let original = index == 1 ? base : (index == 5 ? Self.evening(task) : task)
        let changed = try command.apply(to: original, at: now)
        #expect(changed != original)
        #expect(command.inverse.inverse == command)
        #expect(try command.inverse.apply(to: changed, at: now) == original)
        guard case let .update(_, _, changes) = command else {
            Issue.record("expected an update")
            return
        }
        let set = [changes.deadline != nil, changes.start != nil, changes.evening != nil].filter { $0 }
        #expect(set.count == 1)
        #expect(changes.title == nil && changes.due == nil && changes.priority == nil)
    }

    private static func evening(_ task: TaskItem) -> TaskItem {
        var task = task
        task.evening = true
        return task
    }

    @Test("A planning command that changes nothing is nil")
    func unchanged() {
        #expect(Command.setDeadline(task, to: nil) == nil)
        #expect(Command.setStart(task, to: nil) == nil)
        #expect(Command.setEvening(task, to: false) == nil)
        var parked = task
        parked.start = .someday
        #expect(Command.setStart(parked, to: .someday) == nil)
    }

    @Test("Field changes cover the planning fields: from/to, inverse, apply and emptiness")
    func taskChanges() {
        var edited = task
        edited.deadline = today
        edited.start = .date(today.adding(days: 1))
        edited.evening = true
        let changes = TaskChanges(from: task, to: edited)
        #expect(changes.deadline == FieldChange(old: nil, new: today))
        #expect(changes.start == FieldChange(old: nil, new: .date(today.adding(days: 1))))
        #expect(changes.evening == FieldChange(old: false, new: true))
        #expect(!changes.isEmpty)
        #expect(TaskChanges(deadline: FieldChange(old: nil, new: today)).isEmpty == false)
        #expect(TaskChanges(start: FieldChange(old: nil, new: .someday)).isEmpty == false)
        #expect(TaskChanges(evening: FieldChange(old: false, new: true)).isEmpty == false)
        var applied = task
        changes.apply(to: &applied)
        #expect(applied == edited)
        changes.inverse.apply(to: &applied)
        #expect(applied == task)
        // Editing the due date never changes the deadline ("Editing `due` never changes it").
        var rescheduled = edited
        rescheduled.due = .allDay(today.adding(days: 9))
        #expect(TaskChanges(from: edited, to: rescheduled).deadline == nil)
    }

    @Test("Someday clears the due date; undo restores it; a start date and leaving Someday keep due as it is")
    func somedayClearsDue() throws {
        // "Someday parks the task: … and its due date is cleared (a repeating task stops
        // repeating)" (docs/deadlines-and-start-dates.md).
        var dated = task
        dated.due = .floating(today.adding(days: 2), hour: 9)
        let park = try #require(Command.setStart(dated, to: .someday, id: "c"))
        guard case let .update(_, _, changes) = park else {
            Issue.record("expected an update")
            return
        }
        #expect(changes.start == FieldChange(old: nil, new: .someday))
        #expect(changes.due == FieldChange(old: dated.due, new: nil))
        let parked = try park.apply(to: dated, at: now)
        #expect(parked.start == .someday && parked.due == nil)
        #expect(try park.inverse.apply(to: parked, at: now) == dated)

        // A start date writes only `start`.
        let deferral = try #require(Command.setStart(dated, to: .date(today.adding(days: 1))))
        #expect(try deferral.apply(to: dated, at: now).due == dated.due)
        // Leaving Someday does not bring a due date back.
        let back = try #require(Command.setStart(parked, to: nil))
        #expect(try back.apply(to: parked, at: now).due == nil)
        // Parking a task that is already in Someday changes nothing.
        #expect(Command.setStart(parked, to: .someday) == nil)
    }

    @Test("Commands with planning fields survive a Codable round trip")
    func codable() throws {
        let command = try #require(Command.setStart(task, to: .someday, id: "c"))
        #expect(try JSONDecoder().decode(Command.self, from: JSONEncoder().encode(command)) == command)
    }
}

@Suite("Planning fields: data safety")
struct PlanningDataSafetyTests {
    let series = TaskItem(
        id: "s", title: "Water plants", due: .allDay(today), createdAt: now,
        serverFacts: TaskServerFacts(recurrence: "every day"))
    let record = TaskItem(
        id: "r", title: "Water plants", due: .allDay(today), createdAt: now,
        serverFacts: TaskServerFacts(seriesID: "s", occurrenceDate: today))

    @Test("Parking a repeating series in Someday ends it")
    func recurringSomeday() throws {
        // Issue #221: "Parking a repeating task in Someday clears its due date and so ends
        // the repetition" (upstream docs/recurrence.md).
        #expect(series.canPark)
        let park = try #require(Command.setStart(series, to: .someday))
        guard case let .update(_, _, changes) = park else {
            Issue.record("expected an update")
            return
        }
        #expect(changes.recurrence == FieldChange(old: "every day", new: nil))
        #expect(series.unsupportedWrite(for: park) == nil)
        let parkedSeries = try park.apply(to: series, at: now)
        #expect(!parkedSeries.isRecurring && parkedSeries.due == nil && parkedSeries.isSomeday)
        #expect(try park.inverse.apply(to: parkedSeries, at: now) == series)
        // Un-parking (clearing Someday) is a plain write.
        var parked = series
        parked.start = .someday
        #expect(parked.unsupportedWrite(for: Command.setStart(parked, to: nil)!) == nil)
    }

    @Test("A start date, the deadline and This Evening are plain writes on a series and on a record")
    func plainWrites() throws {
        for task in [series, record] {
            #expect(task.canPark)
            let commands = [
                Command.setStart(task, to: .date(today.adding(days: 1)))!,
                Command.setDeadline(task, to: today.adding(days: 2))!,
                Command.setEvening(task, to: true)!,
            ]
            for command in commands {
                #expect(task.unsupportedWrite(for: command) == nil)
                _ = try command.apply(to: task, at: now)
            }
        }
        #expect(record.canPark)
        #expect(record.unsupportedWrite(for: Command.setStart(record, to: .someday)!) == nil)
    }
}
