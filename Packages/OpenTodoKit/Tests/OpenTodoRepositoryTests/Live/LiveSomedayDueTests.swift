import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #101: a due date brings a task back from Someday ("Giving it a due date or a
/// start date brings it back", upstream docs/deadlines-and-start-dates.md v1.15.0), on
/// both stores and in parity with ``FixtureRepository``.
@Suite("LiveRepository: a due date brings a task back from Someday")
struct LiveSomedayDueTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func parked(_ id: TaskID, due: Due? = nil) -> TaskItem {
        TaskItem(id: id, title: "Pottery course", due: due, start: .someday, createdAt: Fixtures.referenceDate)
    }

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

    private func fields(_ ops: [PendingOp]) -> Set<String> {
        Set(ops.map { "\($0.entity.description).\($0.field)" })
    }

    @Test(
        "Setting a due date writes start: null in the same batch, with the reminder ops; undo parks it again",
        arguments: StoreKind.allCases)
    func dueBringsBack(kind: StoreKind) async throws {
        let h = try await pulled(kind, [parked("t")]) { server in
            // A relative reminder without a due date does not fire (`fire_at` null).
            server.write("reminder", "r", "task_id", .string("t"), ts: 1)
            server.write("reminder", "r", "kind", .string("relative"), ts: 1)
            server.write("reminder", "r", "offset_minutes", .number(-15), ts: 1)
            server.write("reminder", "r", "fire_at", .null, ts: 1)
            server.write("reminder", "r", "deleted_at", .null, ts: 1)
        }
        let stored = try #require(try await h.task("t"))
        #expect(stored.isSomeday)
        var edited = stored
        edited.due = .allDay(CalendarDay(year: 2026, month: 3, day: 12))
        let change = try #require(Command.update(stored, to: edited))
        try await h.repository.perform(change)

        let ops = try await h.store.pendingOps(.command(change.id), limit: nil)
        #expect(
            fields(ops) == [
                "task:t.due", "task:t.start", "reminder:r.fire_at", "reminder:r.delivered_at",
                "reminder:r.dismissed_at",
            ])
        // One batch: the same timestamp and device.
        #expect(Set(ops.map(\.ts)).count == 1)
        #expect(Set(ops.map(\.device)).count == 1)
        let back = try #require(try await h.task("t"))
        #expect(back.start == nil && back.due == .allDay(CalendarDay(year: 2026, month: 3, day: 12)))

        await h.repository.flush()
        #expect(h.server.task("t")?["start"] == .null)
        #expect(h.server.task("t")?["due"] == .object(["date": .string("2026-03-12")]))
        // 12 March 09:00 Berlin (CET) = 08:00Z, minus 15 minutes.
        #expect(h.server.entity("reminder", "r")?["fire_at"] == .number(1_773_301_500_000))
        let startTS = try #require(h.server.register("task", "t", "start"))
        let dueTS = try #require(h.server.register("task", "t", "due"))
        #expect(startTS.ts == dueTS.ts && startTS.device == dueTS.device)

        // Undo puts it back into Someday without a due date, again in one batch.
        let undo = try await h.repository.undo(change.id)
        let undoOps = try await h.store.pendingOps(.command(undo), limit: nil)
        #expect(fields(undoOps).isSuperset(of: ["task:t.due", "task:t.start", "reminder:r.fire_at"]))
        #expect(Set(undoOps.map(\.ts)).count == 1)
        await h.repository.flush()
        #expect(h.server.task("t")?["start"] == .string("someday"))
        #expect(h.server.task("t")?["due"] == .null)
        #expect(h.server.entity("reminder", "r")?["fire_at"] == .null)
        #expect(try await h.task("t") == stored.withSyncState(of: try await h.task("t")))
    }

    @Test("A command built from a stale copy is resolved against the stored task", arguments: StoreKind.allCases)
    func staleCommand(kind: StoreKind) async throws {
        let h = try await pulled(kind, [parked("t")])
        // Built before the task was parked: it only knows the due change.
        let stale = Command.update(
            id: "c1", taskID: "t",
            changes: TaskChanges(due: FieldChange(old: nil, new: .allDay(Self.today.adding(days: 2)))))
        try await h.repository.perform(stale)
        #expect(fields(try await h.store.pendingOps(.command("c1"), limit: nil)) == ["task:t.due", "task:t.start"])
        #expect(try await h.task("t")?.start == nil)
        await h.repository.flush()
        // Undo restores both fields, because the resolved command was kept.
        try await h.repository.undo("c1")
        let restored = try #require(try await h.task("t"))
        #expect(restored.start == .someday && restored.due == nil)
        await h.repository.flush()
        #expect(h.server.task("t")?["start"] == .string("someday"))
    }

    @Test("Clearing a due date parks nothing; a start date stays", arguments: StoreKind.allCases)
    func clearingAndDeferred(kind: StoreKind) async throws {
        // A parked task with a due date, as the REST API can leave it.
        let deferred = TaskItem(
            id: "d", title: "Paint the shed", start: .date(Self.today.adding(days: 5)),
            createdAt: Fixtures.referenceDate)
        let open = TaskItem(id: "o", title: "Open", due: .allDay(Self.today), createdAt: Fixtures.referenceDate)
        let h = try await pulled(kind, [parked("p", due: .allDay(Self.today)), deferred, open])

        for id: TaskID in ["p", "o"] {
            let stored = try #require(try await h.task(id))
            var cleared = stored
            cleared.due = nil
            let change = try #require(Command.update(stored, to: cleared))
            try await h.repository.perform(change)
            #expect(fields(try await h.store.pendingOps(.command(change.id), limit: nil)) == ["task:\(id).due"])
        }
        #expect(try await h.task("p")?.start == .someday)
        #expect(try await h.task("o")?.start == nil)

        let storedDeferred = try #require(try await h.task("d"))
        var dated = storedDeferred
        dated.due = .allDay(Self.today.adding(days: 6))
        let change = try #require(Command.update(storedDeferred, to: dated))
        try await h.repository.perform(change)
        #expect(fields(try await h.store.pendingOps(.command(change.id), limit: nil)) == ["task:d.due"])
        #expect(try await h.task("d")?.start == .date(Self.today.adding(days: 5)))
    }

    @Test("A due date brings a parked series back from Someday in one batch", arguments: StoreKind.allCases)
    func series(kind: StoreKind) async throws {
        let h = try await pulled(kind, [parked("s")]) { server in
            server.write("s", "recurrence", .string("every day"), ts: 2)
        }
        let series = try #require(try await h.task("s"))
        #expect(series.isRecurring && series.isSomeday)
        var dated = series
        dated.due = .allDay(Self.today)
        let change = try #require(Command.update(series, to: dated))
        // Issue #221: a series' due change is a plain write (it had none, so no other date
        // moves with it).
        try await h.repository.perform(change)
        #expect(fields(try await h.store.pendingOps(.command(change.id), limit: nil)) == ["task:s.due", "task:s.start"])
        #expect(try await h.task("s")?.start == nil)
        #expect(try await h.task("s")?.isRecurring == true)
    }

    @Test("LiveRepository and FixtureRepository agree, after the change and after undo", arguments: StoreKind.allCases)
    func fixtureParity(kind: StoreKind) async throws {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(kind, tasks: data.tasks, projects: data.projects)
            let fixture = FixtureRepository(
                projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar,
                now: { Fixtures.referenceDate })
            let pottery = try #require(data.tasks.first { $0.id == T.potteryCourse.id(language) })
            #expect(pottery.isSomeday)

            var tomorrow = pottery
            tomorrow.due = .allDay(Self.today.adding(days: 1))
            let reschedule = try #require(Command.update(pottery, to: tomorrow, id: "c1"))
            try await h.repository.perform(reschedule)
            try await fixture.perform(reschedule)
            try await expectSame(h, fixture, pottery.id, start: nil)

            try await h.repository.undo("c1")
            try await fixture.undo("c1")
            try await expectSame(h, fixture, pottery.id, start: .someday)

            // A stale command (due only) is resolved the same way in both.
            let stale = Command.update(
                id: "c2", taskID: pottery.id,
                changes: TaskChanges(due: FieldChange(old: nil, new: .allDay(Self.today))))
            try await h.repository.perform(stale)
            try await fixture.perform(stale)
            try await expectSame(h, fixture, pottery.id, start: nil)
            try await h.repository.undo("c2")
            try await fixture.undo("c2")
            try await expectSame(h, fixture, pottery.id, start: .someday)
        }
    }

    /// The task, Today, Upcoming, the Inbox and the counts agree (sync states aside).
    private func expectSame(
        _ h: Harness, _ fixture: FixtureRepository, _ id: TaskID, start: StartValue?,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let live = try #require(try await h.task(id), sourceLocation: sourceLocation)
        let expected = try #require(await fixture.task(id), sourceLocation: sourceLocation)
        #expect(live.start == start && expected.start == start, sourceLocation: sourceLocation)
        #expect(live.due == expected.due, sourceLocation: sourceLocation)
        let expectedCounts = await fixture.openTaskCountsSnapshot().withoutCompleted
        #expect(
            await firstValue(from: h.repository.openTaskCounts()) { $0 == expectedCounts } != nil,
            sourceLocation: sourceLocation)
        let expectedToday = await fixture.todaySnapshot().all.map(\.id)
        #expect(
            await firstValue(from: h.repository.today()) { $0.all.map(\.id) == expectedToday } != nil,
            sourceLocation: sourceLocation)
        let expectedInbox = await fixture.inboxSnapshot().map(\.id)
        #expect(
            await firstValue(from: h.repository.inbox()) { $0.map(\.id) == expectedInbox } != nil,
            sourceLocation: sourceLocation)
        let expectedDays = await fixture.upcomingSnapshot().map { "\($0.day): \($0.tasks.map(\.id))" }
        #expect(
            await firstValue(from: h.repository.upcoming()) { days in
                days.map { "\($0.day): \($0.tasks.map(\.id))" } == expectedDays
            } != nil, sourceLocation: sourceLocation)
    }
}

extension TaskItem {
    /// This task with `other`'s sync state, to compare everything else.
    fileprivate func withSyncState(of other: TaskItem?) -> TaskItem {
        var task = self
        task.syncState = other?.syncState ?? syncState
        return task
    }
}
