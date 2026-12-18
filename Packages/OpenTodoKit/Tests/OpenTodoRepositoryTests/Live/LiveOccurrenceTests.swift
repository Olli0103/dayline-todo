import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #221: completing and skipping the current occurrence of a repeating series goes
/// to the server's occurrence routes, which plan the next date; the result comes back
/// through sync, and undo writes ordinary sync ops (docs/server-contract.md, "Repeating
/// tasks: complete, skip, reopen and reschedule (D9)").
@Suite("LiveRepository: occurrences of repeating tasks")
struct LiveOccurrenceTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let nextWeek = today.adding(days: 7)
    private static let completePath = "POST /api/v1/tasks/series/occurrences/2026-03-11/complete"

    /// A harness whose store holds the weekly series "series", due today with a deadline
    /// two days later and a start date a day earlier, as pulled from the server.
    private func pulledSeries(_ kind: StoreKind, next: [CalendarDay] = [nextWeek]) async throws -> Harness {
        let h = try await Harness(kind)
        let series = TaskItem(
            id: "series", title: "Take out the bins", due: .allDay(Self.today), deadline: Self.today.adding(days: 2),
            start: .date(Self.today.adding(days: -1)), createdAt: Fixtures.referenceDate)
        h.server.seedSeries(series, next: next)
        await h.repository.refresh()
        #expect(try await h.task("series")?.isRecurring == true)
        return h
    }

    private func recordID(_ date: CalendarDay = today) -> TaskID {
        TaskID("occ-series-\(date)")
    }

    @Test("A known incompatible server receives no occurrence writes", arguments: StoreKind.allCases)
    func serverVersion(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let series = try #require(try await h.task("series"))
        h.server.update { $0.healthVersion = "1.5.0" }
        await h.repository.syncEngine.trigger(.networkAvailable)
        await h.repository.waitUntilIdle()
        let command = Command.complete(series, at: h.clock.now)
        await #expect(throws: AppError.contract(serverVersion: "1.5.0", minimumVersion: "1.6.0")) {
            try await h.repository.perform(command)
        }
        await #expect(throws: AppError.contract(serverVersion: "1.5.0", minimumVersion: "1.6.0")) {
            try await h.repository.performFromWatch(.complete(series, at: h.clock.now))
        }
        #expect(!h.server.requests.contains(Self.completePath))
        h.server.update { $0.healthVersion = "1.15.0" }
        await h.repository.retryFailed()
        try await h.repository.perform(command)
        #expect(h.server.requests.filter { $0 == Self.completePath }.count == 1)
    }

    @Test("Completing a series sends the occurrence and pulls the next date and the record", arguments: StoreKind.allCases)
    func complete(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let series = try #require(try await h.task("series"))
        #expect(series.canChangeCompletion)

        let id = try await h.repository.perform(.complete(series, at: h.clock.now))

        #expect(h.server.requests.contains(Self.completePath))
        let moved = try #require(try await h.task("series"))
        #expect(moved.due == .allDay(Self.nextWeek))
        #expect(moved.deadline == Self.nextWeek.adding(days: 2), "the deadline moves by the same days")
        #expect(moved.start == .date(Self.nextWeek.adding(days: -1)), "the start date moves by the same days")
        #expect(!moved.isCompleted)
        let record = try #require(try await h.task(recordID()))
        #expect(record.completedAt == h.clock.now)
        #expect(record.serverFacts.seriesID == "series")
        #expect(record.serverFacts.occurrenceDate == Self.today)
        #expect(!record.isRecurring)
        #expect(try await h.outbox().isEmpty, "nothing is written locally")
        #expect(try await h.repository.commandSyncStateSnapshot(id) == .confirmed)
        #expect(h.server.task("series")?["due"] == .object(["date": .string("2026-03-18")]))
    }

    @Test("Skipping moves the series on without a record", arguments: StoreKind.allCases)
    func skip(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let series = try #require(try await h.task("series"))
        let action = try #require(OccurrenceAction.skip(series, at: h.clock.now))

        try await h.repository.actOnOccurrence(action)

        #expect(h.server.requests.contains("POST /api/v1/tasks/series/occurrences/2026-03-11/skip"))
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(try await h.task(recordID()) == nil)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("The last occurrence completes the series", arguments: StoreKind.allCases)
    func endOfSeries(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind, next: [])
        let series = try #require(try await h.task("series"))
        let id = try await h.repository.perform(.complete(series, at: h.clock.now))
        let ended = try #require(try await h.task("series"))
        #expect(ended.isCompleted)
        #expect(ended.due == .allDay(Self.today))

        // Undo reopens it; an ended series is then a plain reopen too.
        try await h.repository.undo(id)
        #expect(try await h.task("series")?.isCompleted == false)
        let ops = try await h.outbox()
        #expect(Set(ops.map(\.field)) == ["completed_at", "completed_by"])
        await h.repository.flush()
        #expect(h.server.task("series")?["completed_at"] == .null)
    }

    @Test("Undo puts the series back and trashes the record; redo sends the action again", arguments: StoreKind.allCases)
    func undoAndRedo(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind, next: [Self.nextWeek, Self.nextWeek.adding(days: 7)])
        let series = try #require(try await h.task("series"))
        let id = try await h.repository.perform(.complete(series, at: h.clock.now))
        h.clock.advance(by: 5)

        let undoID = try await h.repository.undo(id)

        let back = try #require(try await h.task("series"))
        #expect(back.due == .allDay(Self.today))
        #expect(back.deadline == Self.today.adding(days: 2))
        #expect(back.start == .date(Self.today.adding(days: -1)))
        let record = try #require(try await h.task(recordID()))
        #expect(record.isDeleted)
        #expect(!record.isCompleted)
        let ops = try await h.store.pendingOps(.command(undoID), limit: nil)
        #expect(
            Set(ops.map { "\($0.entity.id).\($0.field)" }) == [
                "series.due", "series.deadline", "series.start", "occ-series-2026-03-11.deleted_at",
                "occ-series-2026-03-11.completed_at", "occ-series-2026-03-11.completed_by",
                "occ-series-2026-03-11.skipped",
            ])
        let serverTS = try #require(h.server.register("task", "series", "due")?.ts)
        #expect(ops.allSatisfy { $0.ts > serverTS }, "the undo is newer than the server's ops")
        await #expect(throws: CommandError.alreadyUndone(id)) { try await h.repository.undo(id) }

        await h.repository.flush()
        #expect(h.server.task("series")?["due"] == .object(["date": .string("2026-03-11")]))
        #expect(h.server.task("series")?["deadline"] == .string("2026-03-13"))
        #expect(h.server.task(recordID())?["skipped"] == .bool(true))
        #expect(h.server.task(recordID())?["completed_at"] == .null)
        #expect(h.server.task(recordID())?["deleted_at"] != .null)

        // Redo: the same occurrence again.
        let redoID = try await h.repository.undo(undoID)
        #expect(redoID != id)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        let revived = try #require(try await h.task(recordID()))
        #expect(!revived.isDeleted && revived.isCompleted)
    }

    @Test("Offline, the action is refused and nothing is written", arguments: StoreKind.allCases)
    func offline(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let series = try #require(try await h.task("series"))
        h.server.update { $0.network = .offline }

        await #expect(throws: AppError.offline) {
            try await h.repository.perform(.complete(series, at: h.clock.now))
        }

        #expect(try await h.task("series") == series)
        #expect(try await h.outbox().isEmpty)
        h.server.update { $0.network = .up }
        #expect(h.server.task("series")?["due"] == .object(["date": .string("2026-03-11")]))
    }

    @Test("Unsent changes of the series are sent first", arguments: StoreKind.allCases)
    func unsentChangesFirst(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let series = try #require(try await h.task("series"))
        let note = try #require(Command.update(series, to: { var t = series; t.notes = "Blue bin"; return t }()))
        try await h.repository.perform(note)
        let requestsBefore = h.server.requests.count

        try await h.repository.perform(.complete(series, at: h.clock.now))

        let requests = Array(h.server.requests.dropFirst(requestsBefore))
        #expect(requests.first == "POST /api/v1/sync")
        #expect(requests.contains(Self.completePath))
        #expect(h.server.task("series")?["description"] == .string("Blue bin"))
        #expect(h.server.task(recordID())?["description"] == .string("Blue bin"), "the record copies the sent note")
    }

    @Test("A date that is no longer the current occurrence is refused by the server", arguments: StoreKind.allCases)
    func notAnOccurrence(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let series = try #require(try await h.task("series"))
        let stale = OccurrenceAction(kind: .complete, seriesID: "series", date: Self.today.adding(days: -7), at: h.clock.now)

        await #expect(throws: OpenTodoRefusal(statusCode: 400, code: .notAnOccurrence, message: "m")) {
            try await h.repository.actOnOccurrence(stale)
        }

        #expect(try await h.task("series") == series)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A lost answer is retried; the server's refusal of the repeat is recognised", arguments: StoreKind.allCases)
    func lostAnswer(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        h.server.update { $0.dropOccurrenceResponses = 1 }
        let series = try #require(try await h.task("series"))

        let id = try await h.repository.perform(.complete(series, at: h.clock.now))

        #expect(h.server.requests.filter { $0 == Self.completePath }.count == 2)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(try await h.task(recordID())?.isCompleted == true)
        // The undo knows the record it created.
        try await h.repository.undo(id)
        #expect(try await h.task(recordID())?.isDeleted == true)
        #expect(try await h.task("series")?.due == .allDay(Self.today))
    }

    @Test("A plain skip whose answer was lost counts as done when the pull shows it", arguments: StoreKind.allCases)
    func lostSkipAnswer(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        h.server.update { $0.dropOccurrenceResponses = 1 }
        let series = try #require(try await h.task("series"))
        let action = try #require(OccurrenceAction.skip(series, at: h.clock.now))

        try await h.repository.actOnOccurrence(action)

        #expect(h.server.requests.filter { $0.hasSuffix("/skip") }.count == 2)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(try await h.task(recordID()) == nil)
        // Undo knows what the skip changed.
        try await h.repository.undo(action.id)
        let back = try #require(try await h.task("series"))
        #expect(back.due == .allDay(Self.today))
        #expect(back.deadline == Self.today.adding(days: 2))
        await h.repository.flush()
        #expect(h.server.task("series")?["due"] == .object(["date": .string("2026-03-11")]))
    }

    @Test(
        "Retry after an action without an answer sends the same occurrence and recognises it, also after a pull",
        arguments: StoreKind.allCases, [OccurrenceAction.Kind.complete, .skip])
    func retryWithoutAnswer(kind: StoreKind, action actionKind: OccurrenceAction.Kind) async throws {
        let h = try await pulledSeries(kind, next: [Self.nextWeek, Self.nextWeek.adding(days: 7)])
        h.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let series = try #require(try await h.task("series"))
        let command = Command.complete(series, at: h.clock.now)
        let skip = try #require(OccurrenceAction.skip(series, at: h.clock.now))
        func send() async throws {
            switch actionKind {
            case .complete: try await h.repository.perform(command)
            case .skip: try await h.repository.actOnOccurrence(skip)
            }
        }

        await #expect(throws: AppError.self) { try await send() }
        // The first request was applied; a later sync run pulls it before Retry.
        h.server.update { $0.network = .up }
        await h.repository.refresh()
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))

        try await send()

        let path = "POST /api/v1/tasks/series/occurrences/2026-03-11/" + actionKind.rawValue
        let sent = h.server.requests.filter { $0.contains("/occurrences/") }
        #expect(sent.count >= 2 && sent.allSatisfy { $0 == path }, "the same occurrence, never next week's")
        #expect(h.server.task("series")?["due"] == .object(["date": .string("2026-03-18")]))
        // Undo puts back the series as it was before the first attempt.
        try await h.repository.undo(actionKind == .complete ? command.id : skip.id)
        #expect(try await h.task("series")?.due == .allDay(Self.today))
        if actionKind == .complete { #expect(try await h.task(recordID())?.isDeleted == true) }
    }

    @Test("A skip is not taken for done when another device moved the series", arguments: StoreKind.allCases)
    func skipMovedElsewhere(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let series = try #require(try await h.task("series"))
        let action = try #require(OccurrenceAction.skip(series, at: h.clock.now))
        // The web app skipped it meanwhile: a sync write of another device, no record.
        h.server.write("series", "due", .object(["date": .string("2026-03-18")]), ts: 1_773_223_200_000 + 60_000)

        await #expect(throws: OpenTodoRefusal(statusCode: 400, code: .notAnOccurrence, message: "m")) {
            try await h.repository.actOnOccurrence(action)
        }
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek), "the pull shows the other device's move")
        await #expect(throws: CommandError.unknownCommand(action.id)) { try await h.repository.undo(action.id) }
    }

    @Test("A viewer's action is refused with forbidden and writes nothing", arguments: StoreKind.allCases)
    func viewer(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        h.server.update { $0.refuseOccurrences = (403, "forbidden") }
        let series = try #require(try await h.task("series"))

        await #expect(throws: OpenTodoRefusal(statusCode: 403, code: .forbidden, message: "m")) {
            try await h.repository.perform(.complete(series, at: h.clock.now))
        }
        #expect(try await h.task("series") == series)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A series without a due date, or a task without a rule, is not sent", arguments: StoreKind.allCases)
    func notSent(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.seedSeries(TaskItem(id: "undated", title: "Stretch", createdAt: Fixtures.referenceDate), next: [])
        h.server.seed(TaskItem(id: "plain", title: "Plain", due: .allDay(Self.today), createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        let undated = try #require(try await h.task("undated"))
        #expect(!undated.canChangeCompletion)
        #expect(OccurrenceAction.complete(undated, at: h.clock.now) == nil)
        await #expect(throws: CommandError.unsupported("undated", .recurringCompletion)) {
            try await h.repository.perform(.complete(undated, at: h.clock.now))
        }
        let plain = OccurrenceAction(kind: .skip, seriesID: "plain", date: Self.today, at: h.clock.now)
        await #expect(throws: CommandError.unsupported("plain", .recurringCompletion)) {
            try await h.repository.actOnOccurrence(plain)
        }
        #expect(!h.server.requests.contains { $0.contains("/occurrences/") })
    }

    @Test("A completion delivered late is refused when the series has moved since", arguments: StoreKind.allCases)
    func lateDelivery(kind: StoreKind) async throws {
        let h = try await pulledSeries(kind)
        let tapped = h.clock.now
        // Another device completed the occurrence meanwhile: the series is a week later.
        h.server.write("series", "due", .object(["date": .string("2026-03-18")]), ts: 1_773_223_200_000 + 60_000)
        h.clock.advance(by: 300)
        await h.repository.refresh()
        let late = Command.complete(id: .generate(), taskID: "series", completedAt: tapped)

        await #expect(throws: CommandError.unsupported("series", .recurringCompletion)) {
            try await h.repository.perform(late)
        }
        #expect(!h.server.requests.contains { $0.contains("/occurrences/") })
    }
}

/// Issue #221: a due change of a series moves its other dates along, refuses a date with
/// a record, and clearing it (or Someday) ends the series.
@Suite("LiveRepository: rescheduling repeating tasks")
struct LiveSeriesRescheduleTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func pulled(_ kind: StoreKind, records: [(TaskID, CalendarDay, completed: Bool)] = []) async throws
        -> Harness
    {
        let h = try await Harness(kind)
        h.server.seedSeries(
            TaskItem(
                id: "series", title: "Study", due: .allDay(Self.today), deadline: Self.today.adding(days: 1),
                start: .date(Self.today.adding(days: -2)), createdAt: Fixtures.referenceDate),
            rule: "every wednesday", next: [])
        for (id, date, completed) in records {
            h.server.seed(
                TaskItem(
                    id: id, title: "Study", due: .allDay(date), completedAt: completed ? Fixtures.referenceDate : nil,
                    createdAt: Fixtures.referenceDate))
            h.server.write(id, "series_id", .string("series"), ts: 2)
            h.server.write(id, "occurrence_date", .string(date.description), ts: 2)
        }
        await h.repository.refresh()
        return h
    }

    @Test("A new due date moves the deadline and the start date by the same days", arguments: StoreKind.allCases)
    func moveDates(kind: StoreKind) async throws {
        let h = try await pulled(kind)
        let series = try #require(try await h.task("series"))
        #expect(series.canChangeDue)
        var moved = series
        moved.due = .allDay(Self.today.adding(days: 3))
        let change = try #require(Command.update(series, to: moved))

        try await h.repository.perform(change)

        let stored = try #require(try await h.task("series"))
        #expect(stored.deadline == Self.today.adding(days: 4))
        #expect(stored.start == .date(Self.today.adding(days: 1)))
        #expect(Set(try await h.outbox().map(\.field)) == ["due", "deadline", "start"])
        try await h.repository.undo(change.id)
        let back = try #require(try await h.task("series"))
        #expect(back.due == series.due && back.deadline == series.deadline && back.start == series.start)
    }

    @Test("A date with a record of the series is refused", arguments: StoreKind.allCases)
    func dateTaken(kind: StoreKind) async throws {
        let next = Self.today.adding(days: 7)
        let done = TaskID.occurrenceRecord(of: "series", on: next)
        let h = try await pulled(kind, records: [(done, next, completed: true)])
        let series = try #require(try await h.task("series"))
        var moved = series
        moved.due = .allDay(next)
        await #expect(throws: CommandError.unsupported("series", .seriesDateTaken)) {
            try await h.repository.perform(try #require(Command.update(series, to: moved)))
        }
        #expect(try await h.outbox().isEmpty)

        // A trashed record frees its date.
        h.server.write(done, "deleted_at", .number(1_773_223_200_000), ts: 3)
        await h.repository.refresh()
        let fresh = try #require(try await h.task("series"))
        try await h.repository.perform(try #require(Command.update(fresh, to: moved)))
        #expect(try await h.task("series")?.due == .allDay(next))
    }

    @Test("A copy of a record, with another ID, does not take its date", arguments: StoreKind.allCases)
    func copyIsNoRecord(kind: StoreKind) async throws {
        // Upstream `isRecordOf`: a record's ID is derived from the series and its date.
        let next = Self.today.adding(days: 7)
        let h = try await pulled(kind, records: [("copy", next, completed: true)])
        let series = try #require(try await h.task("series"))
        var moved = series
        moved.due = .allDay(next)
        try await h.repository.perform(try #require(Command.update(series, to: moved)))
        #expect(try await h.task("series")?.due == .allDay(next))
    }

    @Test("Someday or a cleared due date ends the series; undo gives the rule back", arguments: StoreKind.allCases)
    func endsSeries(kind: StoreKind) async throws {
        let h = try await pulled(kind)
        let series = try #require(try await h.task("series"))
        #expect(series.canPark)
        let park = try #require(Command.setStart(series, to: .someday))

        try await h.repository.perform(park)

        let parked = try #require(try await h.task("series"))
        #expect(!parked.isRecurring)
        #expect(parked.due == nil && parked.isSomeday)
        let ops = try await h.outbox()
        #expect(Set(ops.map(\.field)) == ["start", "due", "recurrence"])
        #expect(ops.first { $0.field == "recurrence" }.flatMap { jsonValue($0.value) } == .null)
        await h.repository.flush()
        #expect(h.server.task("series")?["recurrence"] == .null)

        try await h.repository.undo(park.id)
        let back = try #require(try await h.task("series"))
        #expect(back.serverFacts.recurrence == "every wednesday")
        #expect(back.due == series.due && back.start == series.start)
        await h.repository.flush()
        #expect(h.server.task("series")?["recurrence"] == .string("every wednesday"))

        // Clearing the due date alone does the same.
        let restored = try #require(try await h.task("series"))
        var undated = restored
        undated.due = nil
        let clear = try #require(Command.update(restored, to: undated))
        try await h.repository.perform(clear)
        #expect(try await h.task("series")?.isRecurring == false)
    }

    @Test("A done or skipped record reopens as an open occurrence", arguments: StoreKind.allCases)
    func reopenRecord(kind: StoreKind) async throws {
        let h = try await pulled(kind, records: [("skipped", Self.today.adding(days: -7), completed: true)])
        h.server.write("skipped", "skipped", .bool(true), ts: 3)
        await h.repository.refresh()
        let record = try #require(try await h.task("skipped"))
        #expect(record.serverFacts.isSkipped && record.canChangeCompletion)
        let reopen = try #require(Command.uncomplete(record))

        try await h.repository.perform(reopen)

        #expect(try await h.outbox().map(\.field) == ["completed_at", "completed_by"])
        #expect(try await h.task("skipped")?.isCompleted == false)
    }
}
