import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// WP-27b (issue #85): the planning commands on the live repository, on both stores:
/// their ops, undo, the #77 refusals, and parity with ``FixtureRepository``.
@Suite("LiveRepository: deadline, start and This Evening")
struct LivePlanningTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func task(_ id: TaskID, _ title: String = "Task", due: Due? = nil) -> TaskItem {
        TaskItem(id: id, title: title, due: due, createdAt: Fixtures.referenceDate)
    }

    /// A harness whose store holds what the server holds after one pull.
    private func pulled(
        _ kind: StoreKind, _ tasks: [TaskItem], extra: (FakeServer) -> Void = { _ in }
    ) async throws -> Harness {
        let h = try await Harness(kind)
        for task in tasks { h.server.seed(task) }
        extra(h.server)
        await h.repository.refresh()
        #expect(try await h.repository.statusSnapshot().lastError == nil)
        return h
    }

    /// The `field = value` pairs of the ops `command` enqueued.
    private func ops(of command: Command, in h: Harness) async throws -> [String] {
        try await h.store.pendingOps(.command(command.id), limit: nil).map { op in
            "\(op.entity.description).\(op.field)=\(String(decoding: op.value, as: UTF8.self))"
        }
    }

    @Test(
        "Each planning command writes one op of its field; undo writes the old value back",
        arguments: StoreKind.allCases)
    func commandsAndUndo(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t", "Return the contract")])
        var current = try #require(try await h.task("t"))

        let deadline = try #require(Command.setDeadline(current, to: Self.today.adding(days: 3)))
        try await h.repository.perform(deadline)
        #expect(try await ops(of: deadline, in: h) == [#"task:t.deadline="2026-03-14""#])
        current = try #require(try await h.task("t"))
        let start = try #require(Command.setStart(current, to: .someday))
        try await h.repository.perform(start)
        #expect(try await ops(of: start, in: h) == [#"task:t.start="someday""#])
        current = try #require(try await h.task("t"))
        let evening = try #require(Command.setEvening(current, to: true))
        try await h.repository.perform(evening)
        // "Every client SHALL set a part by writing `day_part` and `evening` together in one
        // batch" (upstream openspec day-parts, "Day part field"; issue #166): Evening is
        // `day_part: null, evening: true`.
        #expect(try await ops(of: evening, in: h) == ["task:t.evening=true", "task:t.day_part=null"])

        await h.repository.flush()
        #expect(h.server.task("t")?["deadline"] == .string("2026-03-14"))
        #expect(h.server.task("t")?["start"] == .string("someday"))
        #expect(h.server.task("t")?["evening"] == .bool(true))
        let stored = try #require(try await h.task("t"))
        #expect(stored.deadline == Self.today.adding(days: 3) && stored.start == .someday && stored.evening)
        #expect(!stored.isInInbox)

        // Undo, newest first: each puts its own field back and nothing else.
        let undoEvening = try await h.repository.undo(evening.id)
        #expect(
            try await ops(of: .update(id: undoEvening, taskID: "t", changes: TaskChanges()), in: h)
                == ["task:t.evening=false", "task:t.day_part=null"])
        let undoStart = try await h.repository.undo(start.id)
        #expect(
            try await ops(of: .update(id: undoStart, taskID: "t", changes: TaskChanges()), in: h)
                == ["task:t.start=null"])
        let undoDeadline = try await h.repository.undo(deadline.id)
        #expect(
            try await ops(of: .update(id: undoDeadline, taskID: "t", changes: TaskChanges()), in: h)
                == ["task:t.deadline=null"])
        await h.repository.flush()
        #expect(h.server.task("t")?["deadline"] == .null)
        #expect(h.server.task("t")?["start"] == .null)
        #expect(h.server.task("t")?["evening"] == .bool(false))
        let restored = try #require(try await h.task("t"))
        #expect(restored.deadline == nil && restored.start == nil && !restored.evening)
        #expect(restored.isInInbox)

        // Redo (undo of the undo) applies the change again.
        try await h.repository.undo(undoStart)
        #expect(try await h.task("t")?.start == .someday)
    }

    @Test(
        "Someday clears the due date in the same batch, with the reminder ops; undo restores both",
        arguments: StoreKind.allCases)
    func somedayClearsDue(kind: StoreKind) async throws {
        // "**Someday** parks the task: … and its due date is cleared (a repeating task stops
        // repeating)" (docs/deadlines-and-start-dates.md).
        let due = Due.floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30)
        let h = try await pulled(kind, [task("t", "Call", due: due)]) { server in
            // 15 minutes before 09:30 Berlin: 08:15Z.
            server.write("reminder", "relative", "task_id", .string("t"), ts: 1)
            server.write("reminder", "relative", "kind", .string("relative"), ts: 1)
            server.write("reminder", "relative", "offset_minutes", .number(-15), ts: 1)
            server.write("reminder", "relative", "fire_at", .number(1_773_303_300_000), ts: 1)
            server.write("reminder", "relative", "delivered_at", .null, ts: 1)
            server.write("reminder", "relative", "dismissed_at", .null, ts: 1)
            server.write("reminder", "relative", "deleted_at", .null, ts: 1)
        }
        let stored = try #require(try await h.task("t"))
        let park = try #require(Command.setStart(stored, to: .someday))
        try await h.repository.perform(park)
        let parkOps = try await h.store.pendingOps(.command(park.id), limit: nil)
        #expect(
            Set(parkOps.map { "\($0.entity.description).\($0.field)" }) == [
                "task:t.start", "task:t.due", "reminder:relative.fire_at", "reminder:relative.delivered_at",
                "reminder:relative.dismissed_at",
            ])
        // One batch: the same timestamp and device for every op.
        #expect(Set(parkOps.map(\.ts)).count == 1)
        #expect(Set(parkOps.map(\.device)).count == 1)
        let parked = try #require(try await h.task("t"))
        #expect(parked.start == .someday && parked.due == nil)

        await h.repository.flush()
        #expect(h.server.task("t")?["start"] == .string("someday"))
        #expect(h.server.task("t")?["due"] == .null)
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .null)
        let startTS = try #require(h.server.register("task", "t", "start"))
        let dueTS = try #require(h.server.register("task", "t", "due"))
        let fireTS = try #require(h.server.register("reminder", "relative", "fire_at"))
        #expect(startTS.ts == dueTS.ts && dueTS.ts == fireTS.ts)
        #expect(startTS.device == dueTS.device && dueTS.device == fireTS.device)

        // Undo restores start, due and the reminder together, again in one batch.
        let undo = try await h.repository.undo(park.id)
        let undoOps = try await h.store.pendingOps(.command(undo), limit: nil)
        #expect(Set(undoOps.map(\.ts)).count == 1)
        #expect(Set(undoOps.map(\.field)).isSuperset(of: ["start", "due", "fire_at"]))
        await h.repository.flush()
        #expect(h.server.task("t")?["start"] == .null)
        #expect(h.server.task("t")?["due"] != .null)
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .number(1_773_303_300_000))
        let restored = try #require(try await h.task("t"))
        #expect(restored.start == nil && restored.due == due)

        // Park again, then leave Someday for a start date: only `start` is written and the
        // cleared due date does not come back.
        try await h.repository.perform(try #require(Command.setStart(restored, to: .someday)))
        let parkedAgain = try #require(try await h.task("t"))
        let defer2 = try #require(Command.setStart(parkedAgain, to: .date(Self.today.adding(days: 4))))
        try await h.repository.perform(defer2)
        #expect(try await ops(of: defer2, in: h) == [#"task:t.start="2026-03-15""#])
        #expect(try await h.task("t")?.due == nil)
        let deferred = try #require(try await h.task("t"))
        let anytime = try #require(Command.setStart(deferred, to: nil))
        try await h.repository.perform(anytime)
        #expect(try await ops(of: anytime, in: h) == ["task:t.start=null"])
        #expect(try await h.task("t")?.due == nil)
    }

    @Test("A start date writes only start: the due date stays", arguments: StoreKind.allCases)
    func startDateKeepsDue(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t", due: .allDay(Self.today.adding(days: 6)))])
        let current = try #require(try await h.task("t"))
        let deferral = try #require(Command.setStart(current, to: .date(Self.today.adding(days: 2))))
        try await h.repository.perform(deferral)
        #expect(try await ops(of: deferral, in: h) == [#"task:t.start="2026-03-13""#])
        #expect(try await h.task("t")?.due == .allDay(Self.today.adding(days: 6)))
        // Someday on an undated task writes only `start`: there is no due date to clear.
        let h2 = try await pulled(kind, [task("u")])
        let undated = try #require(try await h2.task("u"))
        let park = try #require(Command.setStart(undated, to: .someday))
        try await h2.repository.perform(park)
        #expect(try await ops(of: park, in: h2) == [#"task:u.start="someday""#])
    }

    @Test("A create writes the planning fields that are set, and only those", arguments: StoreKind.allCases)
    func create(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let planned = TaskItem(
            id: "planned", title: "Paint the shed", deadline: Self.today, start: .date(Self.today.adding(days: 5)),
            evening: true, createdAt: h.clock.now)
        let command = Command.create(id: "c1", task: planned)
        try await h.repository.perform(command)
        let fields = try await h.store.pendingOps(.command(command.id), limit: nil).map(\.field)
        #expect(fields.contains("deadline") && fields.contains("start") && fields.contains("evening"))
        let (plain, plainCommand) = try await h.create("Plain")
        let plainFields = try await h.store.pendingOps(.command(plainCommand), limit: nil).map(\.field)
        #expect(Set(plainFields).isDisjoint(with: ["deadline", "start", "evening"]))

        await h.repository.flush()
        #expect(h.server.task("planned")?["deadline"] == .string("2026-03-11"))
        #expect(h.server.task("planned")?["start"] == .string("2026-03-16"))
        #expect(h.server.task("planned")?["evening"] == .bool(true))
        #expect(h.server.task(plain)?["start"] == nil)
        #expect(try await h.task("planned")?.start == .date(Self.today.adding(days: 5)))
    }

    @Test(
        "Planning writes on a series go through; parking it in Someday ends the series",
        arguments: StoreKind.allCases)
    func series(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("series", "Water plants", due: .allDay(Self.today))]) { server in
            server.write("series", "recurrence", .string("every day"), ts: 2)
        }
        let series = try #require(try await h.task("series"))
        #expect(series.isRecurring && series.canPark)

        // "This Evening stays on the series"; a deadline and a start date are plain
        // field writes of the series.
        let evening = try #require(Command.setEvening(series, to: true))
        try await h.repository.perform(evening)
        let afterEvening = try #require(try await h.task("series"))
        let deadline = try #require(Command.setDeadline(afterEvening, to: Self.today.adding(days: 1)))
        try await h.repository.perform(deadline)
        let afterDeadline = try #require(try await h.task("series"))
        let start = try #require(Command.setStart(afterDeadline, to: .date(Self.today)))
        try await h.repository.perform(start)
        #expect(Set(try await h.outbox().map(\.field)) == ["evening", "day_part", "deadline", "start"])
        await h.repository.flush()
        #expect(h.server.task("series")?["recurrence"] == .string("every day"))
        #expect(h.server.task("series")?["evening"] == .bool(true))

        // "Parking a repeating task in Someday clears its due date and so ends the
        // repetition" (docs/recurrence.md): issue #221 writes `recurrence: null` with it.
        let planned = try #require(try await h.task("series"))
        let park = try #require(Command.setStart(planned, to: .someday))
        try await h.repository.perform(park)
        let parkOps = try await h.store.pendingOps(.command(park.id), limit: nil)
        #expect(Set(parkOps.map(\.field)) == ["start", "due", "recurrence"])
        #expect(try await h.task("series")?.isRecurring == false)
        await h.repository.flush()
        #expect(h.server.task("series")?["recurrence"] == .null)
        #expect(h.server.task("series")?["deadline"] == .string("2026-03-12"), "the deadline stays")
    }

    private func reminder(
        _ server: FakeServer, _ id: String, task: String, kind: JSONValue?, offset: JSONValue?,
        fireAt: JSONValue = .number(1_773_300_000_000), deleted: Bool = false
    ) {
        server.write("reminder", id, "task_id", .string(task), ts: 1)
        if let kind { server.write("reminder", id, "kind", kind, ts: 1) }
        if let offset { server.write("reminder", id, "offset_minutes", offset, ts: 1) }
        server.write("reminder", id, "fire_at", fireAt, ts: 1)
        server.write("reminder", id, "delivered_at", .number(1_773_200_000_000), ts: 1)
        server.write("reminder", id, "dismissed_at", .null, ts: 1)
        server.write("reminder", id, "deleted_at", deleted ? .number(1_773_200_000_000) : .null, ts: 1)
    }

    @Test(
        "A deadline change moves the task's deadline reminders in the same batch; others stay",
        arguments: StoreKind.allCases)
    func deadlineReminders(kind: StoreKind) async throws {
        // docs/sync.md: a `deadline` reminder "fires at 09:00 local on the task's deadline
        // plus the offset"; docs/api.md: "A change to `deadline` does the same for the
        // task's deadline reminders"; docs/reminders.md: "in your device's time zone".
        let h = try await pulled(kind, [task("t", "Return the contract"), task("other", "Other")]) { server in
            reminder(server, "deadline", task: "t", kind: .string("deadline"), offset: .number(-60))
            reminder(server, "on-day", task: "t", kind: .string("deadline"), offset: .number(0))
            reminder(server, "relative", task: "t", kind: .string("relative"), offset: .number(-15))
            reminder(server, "absolute", task: "t", kind: .string("absolute"), offset: nil)
            reminder(server, "legacy-absolute", task: "t", kind: nil, offset: nil)
            reminder(server, "deleted", task: "t", kind: .string("deadline"), offset: .number(-30), deleted: true)
            reminder(server, "elsewhere", task: "other", kind: .string("deadline"), offset: .number(-60))
        }
        let stored = try #require(try await h.task("t"))

        // 11 March 09:00 Berlin (CET) = 08:00Z; one hour before = 07:00Z.
        let change = try #require(Command.setDeadline(stored, to: Self.today))
        try await h.repository.perform(change)
        let ops = try await h.store.pendingOps(.command(change.id), limit: nil)
        #expect(
            ops.map { "\($0.entity.description).\($0.field)" } == [
                "task:t.deadline",
                "reminder:deadline.fire_at", "reminder:deadline.delivered_at", "reminder:deadline.dismissed_at",
                "reminder:on-day.fire_at", "reminder:on-day.delivered_at", "reminder:on-day.dismissed_at",
            ])
        // "in the same batch, with the same timestamp and device" as the deadline op.
        #expect(Set(ops.map(\.ts)).count == 1)
        #expect(Set(ops.map(\.device)).count == 1)
        let byField = Dictionary(uniqueKeysWithValues: ops.map { ("\($0.entity.id).\($0.field)", $0.value) })
        #expect(byField["deadline.fire_at"].flatMap(jsonValue) == .number(1_773_212_400_000))
        #expect(byField["on-day.fire_at"].flatMap(jsonValue) == .number(1_773_216_000_000))
        #expect(byField["deadline.delivered_at"].flatMap(jsonValue) == .null)
        #expect(byField["deadline.dismissed_at"].flatMap(jsonValue) == .null)

        await h.repository.flush()
        #expect(h.server.entity("reminder", "deadline")?["fire_at"] == .number(1_773_212_400_000))
        #expect(h.server.entity("reminder", "deadline")?["delivered_at"] == .null)
        for untouched in ["relative", "absolute", "legacy-absolute", "deleted", "elsewhere"] {
            #expect(h.server.register("reminder", untouched, "fire_at")?.ts == 1, "\(untouched)")
        }
        let deadlineTS = try #require(h.server.register("task", "t", "deadline"))
        let fireTS = try #require(h.server.register("reminder", "deadline", "fire_at"))
        #expect(deadlineTS.ts == fireTS.ts && deadlineTS.device == fireTS.device)

        // A summer-time deadline: 1 April 09:00 Berlin (CEST) = 07:00Z; minus an hour = 06:00Z.
        let current = try #require(try await h.task("t"))
        let april = try #require(Command.setDeadline(current, to: CalendarDay(year: 2026, month: 4, day: 1)))
        try await h.repository.perform(april)
        await h.repository.flush()
        #expect(h.server.entity("reminder", "deadline")?["fire_at"] == .number(1_775_023_200_000))

        // "null while it has none": clearing the deadline clears the firing time.
        let inApril = try #require(try await h.task("t"))
        let clear = try #require(Command.setDeadline(inApril, to: nil))
        try await h.repository.perform(clear)
        await h.repository.flush()
        #expect(h.server.entity("reminder", "deadline")?["fire_at"] == .null)
        #expect(h.server.entity("reminder", "on-day")?["fire_at"] == .null)

        // Undo puts the deadline back and the firing time with it, again in one batch.
        let undo = try await h.repository.undo(clear.id)
        let undoOps = try await h.store.pendingOps(.command(undo), limit: nil)
        #expect(Set(undoOps.map(\.ts)).count == 1)
        #expect(
            Set(undoOps.map { "\($0.entity.description).\($0.field)" })
                == [
                    "task:t.deadline", "reminder:deadline.fire_at", "reminder:deadline.delivered_at",
                    "reminder:deadline.dismissed_at", "reminder:on-day.fire_at", "reminder:on-day.delivered_at",
                    "reminder:on-day.dismissed_at",
                ])
        await h.repository.flush()
        #expect(h.server.task("t")?["deadline"] == .string("2026-04-01"))
        #expect(h.server.entity("reminder", "deadline")?["fire_at"] == .number(1_775_023_200_000))

        // A due change never moves a deadline reminder ("never move with the due date").
        let dated = try #require(try await h.task("t"))
        var moved = dated
        moved.due = .allDay(Self.today.adding(days: 2))
        let dueChange = try #require(Command.update(dated, to: moved))
        try await h.repository.perform(dueChange)
        let dueFields = try await h.store.pendingOps(.command(dueChange.id), limit: nil).map {
            "\($0.entity.description).\($0.field)"
        }
        #expect(!dueFields.contains { $0.hasPrefix("reminder:deadline.") || $0.hasPrefix("reminder:on-day.") })
    }

    @Test("An unchanged firing time keeps delivered_at and dismissed_at", arguments: StoreKind.allCases)
    func unchangedDeadlineFiring(kind: StoreKind) async throws {
        // The reminder already fires at 11 March 09:00 Berlin = 08:00Z.
        let h = try await pulled(kind, [task("t")]) { server in
            reminder(
                server, "r", task: "t", kind: .string("deadline"), offset: .number(0),
                fireAt: .number(1_773_216_000_000))
        }
        let stored = try #require(try await h.task("t"))
        let change = try #require(Command.setDeadline(stored, to: Self.today))
        try await h.repository.perform(change)
        #expect(
            try await h.store.pendingOps(.command(change.id), limit: nil).map { "\($0.entity.description).\($0.field)" }
                == ["task:t.deadline", "reminder:r.fire_at"])
    }

    @Test(
        "A deadline change is refused while a reminder's kind is unknown or unclear, or its offset is unusable",
        arguments: StoreKind.allCases)
    func unclearDeadlineReminders(kind: StoreKind) async throws {
        let tasks = ["unclear", "unknown", "no-offset", "fraction", "relative-ok"].map { task(TaskID($0)) }
        let h = try await pulled(kind, tasks) { server in
            reminder(server, "r-unclear", task: "unclear", kind: nil, offset: .number(-15))
            reminder(server, "r-unknown", task: "unknown", kind: .string("arrive-late"), offset: nil)
            reminder(server, "r-no-offset", task: "no-offset", kind: .string("deadline"), offset: nil)
            reminder(server, "r-fraction", task: "fraction", kind: .string("deadline"), offset: .number(-1.5))
            reminder(server, "r-relative", task: "relative-ok", kind: .string("relative"), offset: .number(-15))
        }
        for id in ["unclear", "unknown", "no-offset", "fraction"] {
            let stored = try #require(try await h.task(TaskID(id)))
            let change = try #require(Command.setDeadline(stored, to: Self.today))
            await #expect(throws: CommandError.unsupported(TaskID(id), .deadlineReminder), "\(id)") {
                try await h.repository.perform(change)
            }
            #expect(try await h.task(TaskID(id))?.deadline == nil)
            // Other planning writes on the same task go through.
            let current = try #require(try await h.task(TaskID(id)))
            let evening = try #require(Command.setEvening(current, to: true))
            try await h.repository.perform(evening)
            #expect(
                try await h.store.pendingOps(.command(evening.id), limit: nil).map(\.field) == ["evening", "day_part"])
        }
        #expect(!(try await h.outbox().contains { $0.field == "deadline" || $0.entity.kind == WriteSafety.reminder }))

        // Relative, absolute and location reminders do not follow the deadline.
        let stored = try #require(try await h.task("relative-ok"))
        let change = try #require(Command.setDeadline(stored, to: Self.today))
        try await h.repository.perform(change)
        #expect(try await ops(of: change, in: h) == [#"task:relative-ok.deadline="2026-03-11""#])
    }

    @Test("LiveRepository and FixtureRepository agree after planning commands and undo", arguments: StoreKind.allCases)
    func fixtureParity(kind: StoreKind) async throws {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(kind, tasks: data.tasks, projects: data.projects)
            let fixture = FixtureRepository(
                projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
                now: { Fixtures.referenceDate })
            let byID = Dictionary(uniqueKeysWithValues: data.tasks.map { ($0.id, $0) })
            func sample(_ task: T) throws -> TaskItem { try #require(byID[task.id(language)]) }

            let commands = [
                Command.setStart(try sample(.buyMilk), to: .someday, id: "c1"),
                Command.setDeadline(try sample(.prepareSlides), to: Self.today, id: "c2"),
                Command.setEvening(try sample(.callPlumber), to: true, id: "c3"),
                Command.setStart(try sample(.potteryCourse), to: nil, id: "c4"),
                Command.setStart(try sample(.weekendIdeas), to: .date(Self.today.adding(days: 2)), id: "c5"),
                Command.setDeadline(try sample(.cancelMembership), to: nil, id: "c6"),
                // Someday clears the due date in both repositories.
                Command.setStart(try sample(.bookTable), to: .someday, id: "c7"),
            ].compactMap { $0 }
            #expect(commands.count == 7)
            for command in commands {
                try await h.repository.perform(command)
                try await fixture.perform(command)
            }
            try await h.repository.undo("c3")
            try await fixture.undo("c3")

            try await expectSame(h, fixture, language)
        }
    }

    /// Today, Upcoming, the Inbox and the counts agree; sync states differ by design.
    private func expectSame(
        _ h: Harness, _ fixture: FixtureRepository, _ language: FixtureLanguage,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let expectedToday = await fixture.todaySnapshot()
        let expectedCounts = await fixture.openTaskCountsSnapshot().withoutCompleted
        let ids: @Sendable (TodayBuckets) -> [[TaskID]] = { buckets in
            [buckets.overdue, buckets.today, buckets.evening].map { $0.map(\.id) }
        }
        let liveToday = await firstValue(from: h.repository.today()) { ids($0) == ids(expectedToday) }
        #expect(liveToday != nil, "\(language) Today", sourceLocation: sourceLocation)
        let liveCounts = await firstValue(from: h.repository.openTaskCounts()) { $0 == expectedCounts }
        #expect(liveCounts != nil, "\(language) counts", sourceLocation: sourceLocation)
        let expectedInbox = await fixture.inboxSnapshot().map(\.id)
        let liveInbox = await firstValue(from: h.repository.inbox()) { $0.map(\.id) == expectedInbox }
        #expect(liveInbox != nil, "\(language) Inbox", sourceLocation: sourceLocation)
        let expectedDays = await fixture.upcomingSnapshot().map { ($0.day, $0.tasks.map(\.id)) }
        let liveDays = await firstValue(from: h.repository.upcoming()) { days in
            days.map(\.day) == expectedDays.map(\.0) && days.map { $0.tasks.map(\.id) } == expectedDays.map(\.1)
        }
        #expect(liveDays != nil, "\(language) Upcoming", sourceLocation: sourceLocation)

        // The commands took effect: buy milk is parked (out of the Inbox), the slides are
        // in Today by their deadline, the plumber call is back among the day's tasks.
        let milk = T.buyMilk.id(language)
        #expect(!expectedInbox.contains(milk), sourceLocation: sourceLocation)
        #expect(expectedToday.today.map(\.id).contains(T.prepareSlides.id(language)), sourceLocation: sourceLocation)
        #expect(expectedToday.today.map(\.id).contains(T.callPlumber.id(language)), sourceLocation: sourceLocation)
        #expect(
            !expectedToday.overdue.map(\.id).contains(T.cancelMembership.id(language)), sourceLocation: sourceLocation)
    }
}
