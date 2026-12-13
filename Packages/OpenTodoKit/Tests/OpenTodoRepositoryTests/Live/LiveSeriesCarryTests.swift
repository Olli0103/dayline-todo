import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #223: a new time or zone of a series' due goes to its open occurrence records that
/// still hold the previous one (upstream web/src/lib/seriesPlan.ts v1.15.0, `planCarry`),
/// and undo takes those records back; a series may not be moved onto a date that has a
/// record of any piece of its split lineage (upstream web/src/lib/seriesDates.ts,
/// `seriesDateRefusal`). docs/server-contract.md, "Repeating tasks: complete, skip, reopen
/// and reschedule (D9)".
@Suite("LiveRepository: a series' time carried to its records, and its split lineage")
struct LiveSeriesCarryTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let berlin = TimeZone(identifier: "Europe/Berlin")!

    private static func record(_ date: CalendarDay, of series: TaskID = "series") -> TaskID {
        .occurrenceRecord(of: series, on: date)
    }

    /// A record of `series` on the server, as another device wrote it.
    private func seedRecord(
        _ id: TaskID, of series: TaskID = "series", date: CalendarDay, due: Due, completed: Bool = false,
        skipped: Bool = false, in h: Harness
    ) {
        h.server.seed(
            TaskItem(
                id: id, title: "Practice", due: due, completedAt: completed ? Fixtures.referenceDate : nil,
                createdAt: Fixtures.referenceDate))
        h.server.write(id, "series_id", .string(series.rawValue), ts: 2)
        h.server.write(id, "occurrence_date", .string(date.description), ts: 2)
        if skipped { h.server.write(id, "skipped", .bool(true), ts: 2) }
    }

    /// The series "series", due today at `due`, as pulled from the server.
    private func pulledSeries(_ kind: StoreKind, due: Due) async throws -> Harness {
        let h = try await Harness(kind)
        h.server.seedSeries(
            TaskItem(id: "series", title: "Practice", due: due, createdAt: Fixtures.referenceDate),
            rule: "every week", next: [])
        return h
    }

    private func fields(of command: CommandID, in h: Harness) async throws -> Set<String> {
        Set(try await h.store.pendingOps(.command(command), limit: nil).map { "\($0.entity.id).\($0.field)" })
    }

    private func dueOp(of id: TaskID, command: CommandID, in h: Harness) async throws -> JSONValue? {
        try await h.store.pendingOps(.command(command), limit: nil)
            .first { $0.entity == .task(id) && $0.field == "due" }
            .flatMap { jsonValue($0.value) }
    }

    @Test(
        "A new time goes to the open records that hold the previous one; undo and redo take it back",
        arguments: StoreKind.allCases)
    func carryUndoRedo(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind, due: .floating(Self.today, hour: 9))
        let t = Self.today
        // Moved to the next day, still at 09:00: carried.
        let moved = Self.record(t.adding(days: 7))
        seedRecord(moved, date: t.adding(days: 7), due: .floating(t.adding(days: 8), hour: 9), in: h)
        // An open record with a time of its own, a done one, a skipped one and a copy: not carried.
        let ownTime = Self.record(t.adding(days: 14))
        seedRecord(ownTime, date: t.adding(days: 14), due: .floating(t.adding(days: 14), hour: 10), in: h)
        let done = Self.record(t.adding(days: -7))
        seedRecord(done, date: t.adding(days: -7), due: .floating(t.adding(days: -7), hour: 9), completed: true, in: h)
        let skipped = Self.record(t.adding(days: 21))
        seedRecord(
            skipped, date: t.adding(days: 21), due: .floating(t.adding(days: 21), hour: 9), completed: true,
            skipped: true, in: h)
        seedRecord("copy", date: t.adding(days: 28), due: .floating(t.adding(days: 28), hour: 9), in: h)
        // The moved record's relative reminder follows its due.
        h.server.write("reminder", "rem", "task_id", .string(moved.rawValue), ts: 1)
        h.server.write("reminder", "rem", "kind", .string("relative"), ts: 1)
        h.server.write("reminder", "rem", "offset_minutes", .number(-30), ts: 1)
        h.server.write("reminder", "rem", "fire_at", .number(1_773_300_000_000), ts: 1)
        await h.repository.refresh()
        let series = try #require(try await h.task("series"))
        var evening = series
        evening.due = .floating(t, hour: 18)
        let change = try #require(Command.update(series, to: evening))

        try await h.repository.perform(change)

        #expect(
            try await fields(of: change.id, in: h) == [
                "series.due", "\(moved).due", "rem.fire_at", "rem.delivered_at", "rem.dismissed_at",
            ])
        #expect(
            try await dueOp(of: moved, command: change.id, in: h)
                == .object(["date": .string("2026-03-19"), "time": .string("18:00")]))
        #expect(try await h.task(moved)?.due == .floating(t.adding(days: 8), hour: 18))
        #expect(try await h.task(ownTime)?.due == .floating(t.adding(days: 14), hour: 10))
        #expect(try await h.task(done)?.due == .floating(t.adding(days: -7), hour: 9))
        #expect(try await h.task(skipped)?.due == .floating(t.adding(days: 21), hour: 9))
        #expect(try await h.task("copy")?.due == .floating(t.adding(days: 28), hour: 9))
        let anchor = try #require(Due.floating(t.adding(days: 8), hour: 18).reminderAnchor(in: Fixtures.referenceCalendar))
        let fireAt = Double(Int64((anchor.timeIntervalSince1970 * 1000).rounded()) - 30 * 60_000)
        await h.repository.flush()
        #expect(h.server.task(moved)?["due"] == .object(["date": .string("2026-03-19"), "time": .string("18:00")]))
        #expect(h.server.entity("reminder", "rem")?["fire_at"] == .number(fireAt))
        #expect(h.server.task("series")?["due"] == .object(["date": .string("2026-03-11"), "time": .string("18:00")]))

        // Undo: the series and the carried record back, nothing else touched.
        let undoID = try await h.repository.undo(change.id)
        #expect(try await fields(of: undoID, in: h).isSuperset(of: ["series.due", "\(moved).due", "rem.fire_at"]))
        #expect(try await fields(of: undoID, in: h).allSatisfy { !$0.hasPrefix("\(ownTime)") && !$0.hasPrefix("copy") })
        #expect(try await h.task("series")?.due == .floating(t, hour: 9))
        #expect(try await h.task(moved)?.due == .floating(t.adding(days: 8), hour: 9))
        await h.repository.flush()
        #expect(h.server.task(moved)?["due"] == .object(["date": .string("2026-03-19"), "time": .string("09:00")]))
        #expect(h.server.task(ownTime)?["due"] == .object(["date": .string("2026-03-25"), "time": .string("10:00")]))

        // Redo: carried again.
        try await h.repository.undo(undoID)
        #expect(try await h.task("series")?.due == .floating(t, hour: 18))
        #expect(try await h.task(moved)?.due == .floating(t.adding(days: 8), hour: 18))
        await h.repository.flush()
        #expect(h.server.task(moved)?["due"] == .object(["date": .string("2026-03-19"), "time": .string("18:00")]))
    }

    @Test("A zone goes with the time, and a due without a time leaves the record its date", arguments: StoreKind.allCases)
    func carryZoneAndDateOnly(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind, due: .floating(Self.today, hour: 9))
        let open = Self.record(Self.today.adding(days: 7))
        seedRecord(open, date: Self.today.adding(days: 7), due: .floating(Self.today.adding(days: 7), hour: 9), in: h)
        await h.repository.refresh()
        let series = try #require(try await h.task("series"))
        var zoned = series
        zoned.due = .zoned(Self.today, hour: 8, timeZone: Self.berlin)
        let toZoned = try #require(Command.update(series, to: zoned))

        try await h.repository.perform(toZoned)

        #expect(
            try await dueOp(of: open, command: toZoned.id, in: h)
                == .object([
                    "date": .string("2026-03-18"), "time": .string("08:00"), "tz": .string("Europe/Berlin"),
                ]))
        let stored = try #require(try await h.task("series"))
        var allDay = stored
        allDay.due = .allDay(Self.today)
        let toAllDay = try #require(Command.update(stored, to: allDay))

        try await h.repository.perform(toAllDay)

        #expect(try await dueOp(of: open, command: toAllDay.id, in: h) == .object(["date": .string("2026-03-18")]))
        #expect(try await h.task(open)?.due == .allDay(Self.today.adding(days: 7)))
        // Another day at the same time carries nothing.
        let dated = try #require(try await h.task("series"))
        var later = dated
        later.due = .allDay(Self.today.adding(days: 1))
        let move = try #require(Command.update(dated, to: later))
        try await h.repository.perform(move)
        #expect(try await fields(of: move.id, in: h) == ["series.due"])
    }

    @Test("Undo leaves a record that was done or moved since", arguments: StoreKind.allCases)
    func undoLeavesChangedRecords(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind, due: .floating(Self.today, hour: 9))
        let first = Self.record(Self.today.adding(days: 7))
        let second = Self.record(Self.today.adding(days: 14))
        seedRecord(first, date: Self.today.adding(days: 7), due: .floating(Self.today.adding(days: 7), hour: 9), in: h)
        seedRecord(second, date: Self.today.adding(days: 14), due: .floating(Self.today.adding(days: 14), hour: 9), in: h)
        await h.repository.refresh()
        let series = try #require(try await h.task("series"))
        var evening = series
        evening.due = .floating(Self.today, hour: 18)
        let change = try #require(Command.update(series, to: evening))
        try await h.repository.perform(change)
        await h.repository.flush()
        // Another device completes the first record and moves the second to 07:00.
        let later = Int64(Fixtures.referenceDate.timeIntervalSince1970 * 1000) + 3_600_000
        h.server.write(first, "completed_at", .number(Double(later)), ts: later)
        h.server.write(
            second, "due", .object(["date": .string("2026-03-25"), "time": .string("07:00")]), ts: later)
        await h.repository.refresh()

        let undoID = try await h.repository.undo(change.id)

        #expect(try await fields(of: undoID, in: h) == ["series.due"])
        #expect(try await h.task(first)?.due == .floating(Self.today.adding(days: 7), hour: 18))
        #expect(try await h.task(second)?.due == .floating(Self.today.adding(days: 14), hour: 7))
        #expect(try await h.task("series")?.due == .floating(Self.today, hour: 9))
    }

    @Test("Another change of a series with open records is still refused", arguments: StoreKind.allCases)
    func otherFieldsStillRefused(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind, due: .floating(Self.today, hour: 9))
        let open = Self.record(Self.today.adding(days: 7))
        seedRecord(open, date: Self.today.adding(days: 7), due: .floating(Self.today.adding(days: 7), hour: 9), in: h)
        await h.repository.refresh()
        let series = try #require(try await h.task("series"))
        var both = series
        both.due = .floating(Self.today, hour: 18)
        both.title = "Practise"
        await #expect(throws: CommandError.unsupported("series", .recurringSeriesWithOpenOccurrences)) {
            try await h.repository.perform(try #require(Command.update(series, to: both)))
        }
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task(open)?.due == .floating(Self.today.adding(days: 7), hour: 9))
    }

    // MARK: - The pieces of a split series

    /// The series "root", due today, and its piece "piece", split from it on `splitDate`
    /// and due then; both repeat. `rootCompleted`: the root ended (it completed on its
    /// last date).
    private func pulledLineage(
        _ kind: StoreKind, splitDate: CalendarDay, rootDue: CalendarDay = today, rootCompleted: Bool = false,
        records: [(series: TaskID, date: CalendarDay)]
    ) async throws -> Harness {
        let h = try await Harness(kind)
        h.server.seedSeries(
            TaskItem(
                id: "root", title: "Run", due: .allDay(rootDue),
                completedAt: rootCompleted ? Fixtures.referenceDate : nil, createdAt: Fixtures.referenceDate),
            rule: "every day", next: [])
        h.server.seedSeries(
            TaskItem(id: "piece", title: "Run", due: .allDay(splitDate), createdAt: Fixtures.referenceDate),
            rule: "every day", next: [])
        h.server.write(
            "piece", "split_from", .object(["series": .string("root"), "date": .string(splitDate.description)]), ts: 1)
        for (series, date) in records {
            seedRecord(Self.record(date, of: series), of: series, date: date, due: .allDay(date), completed: true, in: h)
        }
        await h.repository.refresh()
        return h
    }

    private func move(_ id: TaskID, to date: CalendarDay, in h: Harness) async throws {
        let task = try #require(try await h.task(id))
        var moved = task
        moved.due = .allDay(date)
        try await h.repository.perform(try #require(Command.update(task, to: moved)))
    }

    @Test("Records of any piece of a split series take their date for every piece", arguments: StoreKind.allCases)
    func lineageRecords(kind: StoreKind) async throws {
        let t = Self.today
        let h = try await pulledLineage(
            kind, splitDate: t.adding(days: 14), records: [("root", t.adding(days: 3)), ("piece", t.adding(days: 16))])

        await #expect(throws: CommandError.unsupported("piece", .seriesDateTaken)) {
            try await move("piece", to: t.adding(days: 3), in: h)
        }
        await #expect(throws: CommandError.unsupported("root", .seriesDateTaken)) {
            try await move("root", to: t.adding(days: 16), in: h)
        }
        #expect(try await h.outbox().isEmpty)
        try await move("piece", to: t.adding(days: 15), in: h)
        #expect(try await h.task("piece")?.due == .allDay(t.adding(days: 15)))
    }

    @Test("An earlier piece that ended takes its last date", arguments: StoreKind.allCases)
    func lineageEndedPiece(kind: StoreKind) async throws {
        let t = Self.today
        let h = try await pulledLineage(
            kind, splitDate: t.adding(days: 14), rootDue: t.adding(days: 10), rootCompleted: true, records: [])

        await #expect(throws: CommandError.unsupported("piece", .seriesDateTaken)) {
            try await move("piece", to: t.adding(days: 10), in: h)
        }
        try await move("piece", to: t.adding(days: 11), in: h)
        #expect(try await h.task("piece")?.due == .allDay(t.adding(days: 11)))
    }

    @Test("A trashed piece no longer links the lineage", arguments: StoreKind.allCases)
    func trashedPiece(kind: StoreKind) async throws {
        let t = Self.today
        let h = try await pulledLineage(kind, splitDate: t.adding(days: 14), records: [("piece", t.adding(days: 16))])
        h.server.write("piece", "deleted_at", .number(1_773_223_200_000), ts: 3)
        await h.repository.refresh()

        try await move("root", to: t.adding(days: 16), in: h)
        #expect(try await h.task("root")?.due == .allDay(t.adding(days: 16)))
    }
}
