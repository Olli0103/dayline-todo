import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #166: setting and clearing a part of the day and a time sector on the live
/// repository, on both stores: the ops each command sends in one batch, undo, the "one
/// when at a time" rule, the refusal for a repeating series, parity with
/// ``FixtureRepository``, and the `user_prefs.time_sectors` switch.
@Suite("LiveRepository: setting day parts and time sectors")
struct LiveDayPartSectorCommandsTests {
    private typealias T = Fixtures.SampleTask
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func task(
        _ id: TaskID, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, evening: Bool = false,
        dayPart: DayPart? = nil, sector: String? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, deadline: deadline, start: start, evening: evening,
            dayPart: dayPart, sector: sector.flatMap(TimeSector.init(wireValue:)), createdAt: Fixtures.referenceDate)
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

    /// The `field=value` pairs of the ops a command enqueued, sorted, and whether they
    /// form one batch (one timestamp and one device).
    private func ops(of id: CommandID, in h: Harness) async throws -> (pairs: [String], oneBatch: Bool) {
        let ops = try await h.store.pendingOps(.command(id), limit: nil)
        let pairs = ops.map { op in
            "\(op.entity.description).\(op.field)=\(String(decoding: op.value, as: UTF8.self))"
        }
        return (pairs.sorted(), Set(ops.map(\.ts)).count == 1 && Set(ops.map(\.device)).count == 1)
    }

    private func week(_ number: Int) throws -> TimeSector.Period {
        try #require(TimeSector.Period(kind: .week, year: 2026, number: number))
    }

    @Test("A part is sent as day_part and evening in one batch; undo sends the old pair", arguments: StoreKind.allCases)
    func partOfDay(kind: StoreKind) async throws {
        // "Every client SHALL set a part by writing `day_part` and `evening` together in one
        // batch" (openspec day-parts, "Day part field").
        let h = try await pulled(kind, [task("t", due: .floating(Self.today, hour: 9), evening: true)])
        var current = try #require(try await h.task("t"))
        let morning = try #require(Command.setPartOfDay(current, to: .morning))
        try await h.repository.perform(morning)
        let sent = try await ops(of: morning.id, in: h)
        #expect(sent.pairs == [#"task:t.day_part="morning""#, "task:t.evening=false"])
        #expect(sent.oneBatch)
        await h.repository.flush()
        #expect(h.server.task("t")?["day_part"] == .string("morning"))
        #expect(h.server.task("t")?["evening"] == .bool(false))
        current = try #require(try await h.task("t"))
        #expect(current.partOfDay == .morning && current.due == .floating(Self.today, hour: 9))

        // Shift+E: Evening is null/true.
        let evening = try #require(Command.setEvening(current, to: true))
        try await h.repository.perform(evening)
        #expect(try await ops(of: evening.id, in: h).pairs == ["task:t.day_part=null", "task:t.evening=true"])
        await h.repository.flush()

        // Undo, newest first: each sends its old pair (both commands were sent, so undo
        // writes the inverse instead of dropping queued ops).
        let undoEvening = try await h.repository.undo(evening.id)
        #expect(
            try await ops(of: undoEvening, in: h).pairs == [#"task:t.day_part="morning""#, "task:t.evening=false"])
        await h.repository.flush()
        let undoMorning = try await h.repository.undo(morning.id)
        let undone = try await ops(of: undoMorning, in: h)
        #expect(undone.pairs == ["task:t.day_part=null", "task:t.evening=true"] && undone.oneBatch)
        await h.repository.flush()
        #expect(h.server.task("t")?["day_part"] == .null)
        #expect(h.server.task("t")?["evening"] == .bool(true))
        let dayPartTS = try #require(h.server.register("task", "t", "day_part"))
        let eveningTS = try #require(h.server.register("task", "t", "evening"))
        #expect(dayPartTS.ts == eveningTS.ts && dayPartTS.device == eveningTS.device)
        #expect(try await h.task("t")?.partOfDay == .evening)
    }

    @Test(
        "A sector clears the due date (with its reminder ops), the start, This Evening and the part in one batch",
        arguments: StoreKind.allCases)
    func setSector(kind: StoreKind) async throws {
        // Scenario "Sector replaces a fake date"; "The deadline, its reminders, the
        // estimate and the labels SHALL be kept".
        let due = Due.floating(Self.today.adding(days: 5), hour: 9, minute: 30)
        let planned = task(
            "t", due: due, deadline: Self.today.adding(days: 6), start: .date(Self.today), evening: true,
            dayPart: .morning)
        let h = try await pulled(kind, [planned]) { server in
            server.write("reminder", "relative", "task_id", .string("t"), ts: 1)
            server.write("reminder", "relative", "kind", .string("relative"), ts: 1)
            server.write("reminder", "relative", "offset_minutes", .number(-15), ts: 1)
            server.write("reminder", "relative", "fire_at", .number(1_773_648_900_000), ts: 1)
            server.write("reminder", "relative", "delivered_at", .null, ts: 1)
            server.write("reminder", "relative", "dismissed_at", .null, ts: 1)
            server.write("reminder", "relative", "deleted_at", .null, ts: 1)
        }
        let stored = try #require(try await h.task("t"))
        let command = try #require(Command.setSector(stored, to: try week(12)))
        try await h.repository.perform(command)
        let sent = try await ops(of: command.id, in: h)
        #expect(sent.oneBatch)
        #expect(
            Set(sent.pairs).isSuperset(of: [
                #"task:t.sector="2026-W12""#, "task:t.due=null", "task:t.start=null", "task:t.evening=false",
                "task:t.day_part=null", "reminder:relative.fire_at=null",
            ]))
        #expect(!sent.pairs.contains { $0.hasPrefix("task:t.deadline") })
        let after = try #require(try await h.task("t"))
        #expect(after.sector?.wireValue == "2026-W12" && after.due == nil && after.start == nil)
        #expect(!after.evening && after.dayPart == nil && after.deadline == Self.today.adding(days: 6))

        await h.repository.flush()
        #expect(h.server.task("t")?["sector"] == .string("2026-W12"))
        #expect(h.server.task("t")?["due"] == .null)
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .null)

        // One undo restores every field and clears the sector again: `""`, never null.
        let undo = try await h.repository.undo(command.id)
        let undone = try await ops(of: undo, in: h)
        #expect(undone.oneBatch && undone.pairs.contains(#"task:t.sector="""#))
        await h.repository.flush()
        #expect(h.server.task("t")?["sector"] == .string(""))
        let restored = try #require(try await h.task("t"))
        #expect(restored.sector == nil && restored.due == due && restored.start == .date(Self.today))
        #expect(restored.evening && restored.dayPart == .morning)
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .number(1_773_648_900_000))
    }

    @Test("Clearing a sector sends `sector: \"\"` alone", arguments: StoreKind.allCases)
    func clearSector(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t", deadline: Self.today, sector: "2026-W11")])
        let stored = try #require(try await h.task("t"))
        let command = try #require(Command.setSector(stored, to: nil))
        try await h.repository.perform(command)
        #expect(try await ops(of: command.id, in: h).pairs == [#"task:t.sector="""#])
        await h.repository.flush()
        #expect(h.server.task("t")?["sector"] == .string(""))
        let cleared = try #require(try await h.task("t"))
        #expect(cleared.sector == nil && cleared.deadline == Self.today)
    }

    @Test(
        "Dating a sectored task clears the sector in the same batch, judged on the stored task; undo restores it",
        arguments: StoreKind.allCases)
    func datingClearsSector(kind: StoreKind) async throws {
        // Scenario "Dating a sectored task".
        let h = try await pulled(kind, [task("t", sector: "2026-W11"), task("p", sector: "2026-04")])
        let stored = try #require(try await h.task("t"))
        var edited = stored
        edited.due = .allDay(Self.today)
        let dated = try #require(Command.update(stored, to: edited))
        try await h.repository.perform(dated)
        let sent = try await ops(of: dated.id, in: h)
        #expect(sent.pairs == [#"task:t.due={"date":"2026-03-11"}"#, #"task:t.sector="""#])
        #expect(sent.oneBatch)
        #expect(try await h.task("t")?.sector == nil)

        // A command built from a copy that does not know the sector yet: the repository
        // resolves it on the stored task.
        let stale = task("p")
        let start = try #require(Command.setStart(stale, to: .someday))
        try await h.repository.perform(start)
        #expect(try await ops(of: start.id, in: h).pairs == [#"task:p.sector="""#, #"task:p.start="someday""#])
        #expect(try await h.task("p")?.sector == nil)

        await h.repository.flush()
        #expect(h.server.task("t")?["sector"] == .string(""))
        let undo = try await h.repository.undo(dated.id)
        #expect(try await ops(of: undo, in: h).pairs == [#"task:t.due=null"#, #"task:t.sector="2026-W11""#])
        await h.repository.flush()
        #expect(h.server.task("t")?["sector"] == .string("2026-W11"))
        let restored = try #require(try await h.task("t"))
        #expect(restored.sector?.wireValue == "2026-W11" && restored.due == nil)
    }

    @Test("A repeating series is never given a sector: refused, nothing sent", arguments: StoreKind.allCases)
    func repeatingSeries(kind: StoreKind) async throws {
        // "A repeating task SHALL NOT be given a sector from the app".
        let h = try await pulled(kind, [task("s")]) { server in
            server.write("task", "s", "recurrence", .string("every monday"), ts: 2)
        }
        let series = try #require(try await h.task("s"))
        #expect(series.isRecurring && !series.canPlanSector)
        let command = try #require(Command.setSector(series, to: try week(12)))
        await #expect(throws: CommandError.unsupported("s", .recurringSector)) {
            try await h.repository.perform(command)
        }
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("s")?.sector == nil)
        // A part of the day is a plain write on a series.
        let part = try #require(Command.setPartOfDay(series, to: .afternoon))
        try await h.repository.perform(part)
        #expect(try await ops(of: part.id, in: h).pairs == [#"task:s.day_part="afternoon""#, "task:s.evening=false"])
    }

    @Test(
        "LiveRepository and FixtureRepository agree after part and sector commands and undo",
        arguments: StoreKind.allCases)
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
                Command.setPartOfDay(try sample(.callPlumber), to: .morning, id: "c1"),
                Command.setPartOfDay(try sample(.packGymBag), to: .afternoon, id: "c2"),
                Command.setSector(try sample(.buyMilk), to: try week(12), id: "c3"),
                Command.setSector(try sample(.bookTable), to: try week(11), id: "c4"),
                Command.setEvening(try sample(.morningRun), to: true, id: "c5"),
                Command.setSector(try sample(.chooseWallpaper), to: nil, id: "c6"),
                // Dating a sectored task: the stored sector is cleared in both repositories.
                Command.setStart(try sample(.clearGarage), to: .date(Self.today.adding(days: 3)), id: "c7"),
                Command.setSector(try sample(.potteryCourse), to: try week(13), id: "c8"),
            ].compactMap { $0 }
            #expect(commands.count == 8)
            for command in commands {
                try await h.repository.perform(command)
                try await fixture.perform(command)
            }
            try await h.repository.undo("c4")
            try await fixture.undo("c4")

            let expected = await fixture.allTasks()
            for task in expected {
                let stored = try #require(try await h.task(task.id))
                #expect(
                    stored.dayPart == task.dayPart && stored.evening == task.evening && stored.sector == task.sector
                        && stored.due == task.due && stored.start == task.start,
                    "\(language) \(task.id)")
            }
            let garage = try #require(try await h.task(T.clearGarage.id(language)))
            #expect(garage.sector == nil && garage.start == .date(Self.today.adding(days: 3)))
            #expect(try await h.task(T.buyMilk.id(language))?.sector?.wireValue == "2026-W12")
            #expect(try await h.task(T.bookTable.id(language))?.sector == nil, "undone")
            #expect(try await h.task(T.potteryCourse.id(language))?.start == nil)
            try await expectSame(h, fixture, language)
        }
    }

    /// Today (also grouped and in the due order by part), Upcoming (also in that order),
    /// the Inbox and the counts agree.
    private func expectSame(
        _ h: Harness, _ fixture: FixtureRepository, _ language: FixtureLanguage,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let calendar = Fixtures.referenceCalendar
        let expectedToday = await fixture.todaySnapshot()
        let ids: @Sendable (TodayBuckets) -> [[TaskID]] = { buckets in
            let ordered = buckets.orderedByDayPart(calendar: calendar)
            let grouped = buckets.groupedByDayPart(calendar: calendar)
            return [buckets.overdue, buckets.today, buckets.evening, ordered.overdue, ordered.today, ordered.evening]
                .map { $0.map(\.id) }
                + [grouped.anyTime, grouped.morning, grouped.afternoon, grouped.evening].map { $0.map(\.id) }
        }
        let liveToday = await firstValue(from: h.repository.today()) { ids($0) == ids(expectedToday) }
        #expect(liveToday != nil, "\(language) Today", sourceLocation: sourceLocation)
        let expectedCounts = await fixture.openTaskCountsSnapshot().withoutCompleted
        let liveCounts = await firstValue(from: h.repository.openTaskCounts()) { $0 == expectedCounts }
        #expect(liveCounts != nil, "\(language) counts", sourceLocation: sourceLocation)
        let expectedInbox = await fixture.inboxSnapshot().map(\.id)
        let liveInbox = await firstValue(from: h.repository.inbox()) { $0.map(\.id) == expectedInbox }
        #expect(liveInbox != nil, "\(language) Inbox", sourceLocation: sourceLocation)
        let days: @Sendable ([UpcomingDay]) -> [[TaskID]] = { days in
            days.map { $0.tasks.map(\.id) } + days.map { $0.orderedByDayPart(calendar: calendar).tasks.map(\.id) }
        }
        let expectedDays = await fixture.upcomingSnapshot()
        let liveDays = await firstValue(from: h.repository.upcoming()) { live in
            live.map(\.day) == expectedDays.map(\.day) && days(live) == days(expectedDays)
        }
        #expect(liveDays != nil, "\(language) Upcoming", sourceLocation: sourceLocation)
        #expect(!expectedInbox.contains(T.buyMilk.id(language)), "a sector takes a task out of the Inbox")
    }

    @Test("Live: time sectors are offered only while user_prefs.time_sectors is \"on\"", arguments: StoreKind.allCases)
    func liveTimeSectorsSetting(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let stream = h.repository.offersTimeSectors()
        #expect(await firstValue(from: stream) == false, "No value synced: off")

        h.server.write("user_prefs", "me", "time_sectors", .string("on"), ts: 5)
        await h.repository.refresh()
        #expect(await firstValue(from: stream) { $0 } != nil)

        // The web app turns it off with "" (web/src/lib/sectorPrefs.ts); anything but "on"
        // is off: another spelling, another type, null.
        for (ts, value) in [(6, JSONValue.string("")), (8, .string("On")), (10, .bool(true)), (12, .null)] {
            h.server.write("user_prefs", "me", "time_sectors", value, ts: Int64(ts))
            await h.repository.refresh()
            #expect(await firstValue(from: stream) { !$0 } != nil, "\(value)")
            h.server.write("user_prefs", "me", "time_sectors", .string("on"), ts: Int64(ts + 1))
            await h.repository.refresh()
            #expect(await firstValue(from: stream) { $0 } != nil)
        }
        // The two switches are independent.
        #expect(await firstValue(from: h.repository.groupsTodayByDayPart()) == false)
        #expect(h.server.sentOps.isEmpty, "Reading the setting never writes it")
    }

    @Test("Fixture: time sectors are off until set and follow changes")
    func fixtureTimeSectorsSetting() async {
        let data = Fixtures.sample(.english)
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        let stream = repository.offersTimeSectors()
        #expect(await firstValue(from: stream) == false)
        await repository.setOffersTimeSectors(true)
        #expect(await firstValue(from: stream) { $0 } != nil)
        await repository.setOffersTimeSectors(false)
        #expect(await firstValue(from: stream) { !$0 } != nil)
    }
}
