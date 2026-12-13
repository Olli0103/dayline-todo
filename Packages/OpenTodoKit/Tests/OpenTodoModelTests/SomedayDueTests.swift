import Foundation
import Testing
@testable import OpenTodoModel

// Issue #101: "Giving it a due date or a start date brings it back" (upstream
// docs/deadlines-and-start-dates.md v1.15.0, on Someday).

private let now = Date(timeIntervalSince1970: 1_773_223_200)
private let today = CalendarDay(year: 2026, month: 3, day: 11)

private func parked(due: Due? = nil, facts: TaskServerFacts = .none) -> TaskItem {
    TaskItem(id: "t", title: "Pottery course", due: due, start: .someday, createdAt: now, serverFacts: facts)
}

@Suite("Someday: a due date brings a task back")
struct SomedayDueTests {
    @Test("Setting a due date on a task in Someday also clears start; undo parks it again")
    func dueBringsBack() throws {
        let task = parked()
        var edited = task
        edited.due = .allDay(today.adding(days: 1))
        let command = try #require(Command.update(task, to: edited, id: "c"))
        guard case let .update(_, _, changes) = command else {
            Issue.record("expected an update")
            return
        }
        #expect(changes.due == FieldChange(old: nil, new: .allDay(today.adding(days: 1))))
        #expect(changes.start == FieldChange(old: .someday, new: nil))
        let back = try command.apply(to: task, at: now)
        #expect(back.start == nil && back.due == .allDay(today.adding(days: 1)))
        #expect(!back.isSomeday)
        #expect(try command.inverse.apply(to: back, at: now) == task)
        #expect(command.inverse.inverse == command)
    }

    @Test("A timed or zoned due date brings it back too")
    func everyDueKind() throws {
        for due in [
            Due.floating(today, hour: 18), .zoned(today, hour: 9, timeZone: TimeZone(identifier: "Asia/Tokyo")!),
        ] {
            var edited = parked()
            edited.due = due
            let command = try #require(Command.update(parked(), to: edited))
            #expect(try command.apply(to: parked(), at: now).start == nil)
        }
    }

    @Test("Clearing a due date parks nothing and unparks nothing")
    func clearingDue() throws {
        // A parked task with a due date can come from the REST API ("it does not clear `due`
        // when parking").
        let task = parked(due: .allDay(today))
        var edited = task
        edited.due = nil
        let command = try #require(Command.update(task, to: edited))
        guard case let .update(_, _, changes) = command else {
            Issue.record("expected an update")
            return
        }
        #expect(changes.start == nil)
        #expect(try command.apply(to: task, at: now).start == .someday)

        let open = TaskItem(id: "o", title: "Open", due: .allDay(today), createdAt: now)
        var undated = open
        undated.due = nil
        let clear = try #require(Command.update(open, to: undated))
        #expect(try clear.apply(to: open, at: now).start == nil)
    }

    @Test("Moving the due date of a parked task that has one also brings it back")
    func movingDue() throws {
        let task = parked(due: .allDay(today))
        var edited = task
        edited.due = .allDay(today.adding(days: 3))
        let command = try #require(Command.update(task, to: edited))
        #expect(try command.apply(to: task, at: now).start == nil)
    }

    @Test("Only Someday is affected: a start date stays, and a command that sets start itself wins")
    func onlySomeday() throws {
        let deferred = TaskItem(
            id: "d", title: "Paint the shed", start: .date(today.adding(days: 5)), createdAt: now)
        var edited = deferred
        edited.due = .allDay(today.adding(days: 6))
        let command = try #require(Command.update(deferred, to: edited))
        #expect(try command.apply(to: deferred, at: now).start == .date(today.adding(days: 5)))

        // A command that changes start itself is left as it is.
        var both = parked()
        both.due = .allDay(today)
        both.start = .date(today)
        let explicit = try #require(Command.update(parked(), to: both))
        #expect(try explicit.apply(to: parked(), at: now).start == .date(today))
    }

    @Test("The rule is judged on the current task: a stale command is resolved, others are unchanged")
    func resolving() {
        let stale = Command.update(
            id: "c", taskID: "t", changes: TaskChanges(due: FieldChange(old: nil, new: .allDay(today))))
        guard case let .update(_, _, changes) = stale.bringingBackFromSomeday(current: parked()) else {
            Issue.record("expected an update")
            return
        }
        #expect(changes.start == FieldChange(old: .someday, new: nil))
        #expect(stale.bringingBackFromSomeday(current: nil) == stale)
        let open = TaskItem(id: "t", title: "Open", createdAt: now)
        #expect(stale.bringingBackFromSomeday(current: open) == stale)
        let complete = Command.complete(parked(), at: now, id: "k")
        #expect(complete.bringingBackFromSomeday(current: parked()) == complete)
        let clear = Command.update(
            id: "c", taskID: "t", changes: TaskChanges(due: FieldChange(old: .allDay(today), new: nil)))
        #expect(clear.bringingBackFromSomeday(current: parked(due: .allDay(today))) == clear)
    }

    @Test("Series and occurrence rules still apply")
    func seriesAndRecords() throws {
        // A parked series from the server: since issue #221 its due change is a plain
        // write, and it comes back from Someday like any task.
        let series = parked(facts: TaskServerFacts(recurrence: "every day"))
        var dated = series
        dated.due = .allDay(today)
        let seriesChange = try #require(Command.update(series, to: dated))
        #expect(series.unsupportedWrite(for: seriesChange) == nil)
        #expect(try seriesChange.apply(to: series, at: now).start == nil)
        // An occurrence record with its date may move; it comes back from Someday.
        let record = parked(facts: TaskServerFacts(seriesID: "s", occurrenceDate: today))
        var moved = record
        moved.due = .allDay(today.adding(days: 1))
        let recordChange = try #require(Command.update(record, to: moved))
        #expect(record.unsupportedWrite(for: recordChange) == nil)
        #expect(try recordChange.apply(to: record, at: now).start == nil)
        // A record without `occurrence_date` stays refused.
        let undatedRecord = parked(facts: TaskServerFacts(seriesID: "s"))
        var movedUndated = undatedRecord
        movedUndated.due = .allDay(today)
        let undatedChange = try #require(Command.update(undatedRecord, to: movedUndated))
        #expect(undatedRecord.unsupportedWrite(for: undatedChange) == .occurrenceWithoutDateDueChange)
    }
}
