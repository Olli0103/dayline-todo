import Foundation
import Testing
@testable import OpenTodoModel

private let t0 = Date(timeIntervalSince1970: 1_773_223_200)
private let day = CalendarDay(year: 2026, month: 3, day: 11)

private func task(_ facts: TaskServerFacts = .none, title: String = "Run", notes: String? = nil) -> TaskItem {
    TaskItem(id: "t", title: title, notes: notes, due: .allDay(day), createdAt: t0, serverFacts: facts)
}

private func berlin() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}

/// Issue #77: which writes the model itself refuses, and the values it exposes for display.
@Suite("Data safety: model rules")
struct DataSafetyTests {
    @Test("The encrypted envelope is recognised; ordinary text is not")
    func encryptedEnvelope() {
        #expect(EncryptedValue.isEncrypted("enc:v1:AAEC"))
        #expect(EncryptedValue.isEncrypted("enc:v12:AAEC"))
        for plain in ["", "enc:", "enc:v1", "enc:vx:AAEC", "Encrypted: v1", "enc:v:AAEC"] {
            #expect(!EncryptedValue.isEncrypted(plain))
        }
        #expect(!EncryptedValue.isEncrypted(nil))
        let secret = task(title: "enc:v1:AAEC", notes: "enc:v1:BBEC")
        #expect(secret.isTitleEncrypted && secret.areNotesEncrypted)
        #expect(!secret.canEditTitle && !secret.canEditNotes)
    }

    @Test("A plain task allows every command")
    func plainTask() throws {
        let plain = task()
        #expect(plain.canChangeCompletion && plain.canChangeDue && plain.canEditNotes && plain.canDelete)
        var edited = plain
        edited.title = "Walk"
        edited.notes = "Park"
        edited.due = nil
        let commands: [Command?] = [
            .complete(plain, at: t0), Command.update(plain, to: edited), Command.move(plain, toProject: "p"),
            .delete(plain),
        ]
        for command in commands.compactMap({ $0 }) {
            #expect(plain.unsupportedWrite(for: command) == nil)
            _ = try command.apply(to: plain, at: t0)
        }
    }

    @Test("A repeating series is completed through the server; reopening an ended one and due changes pass")
    func series() throws {
        let series = task(TaskServerFacts(recurrence: "every day"))
        // Issue #221: completion is an occurrence action, offered while it has a due date.
        #expect(series.isRecurring && series.canChangeCompletion && series.canChangeDue)
        #expect(series.currentOccurrence == day && series.canActOnOccurrence)
        #expect(throws: CommandError.unsupported("t", .recurringCompletion)) {
            try Command.complete(series, at: t0).apply(to: series, at: t0)
        }
        var undated = series
        undated.due = nil
        #expect(!undated.canChangeCompletion && undated.currentOccurrence == nil)
        var ended = series
        ended.completedAt = t0
        #expect(ended.canChangeCompletion && ended.currentOccurrence == nil)
        #expect(try #require(Command.uncomplete(ended)).apply(to: ended, at: t0).completedAt == nil)
        var moved = series
        moved.due = .allDay(day.adding(days: 1))
        #expect(try #require(Command.update(series, to: moved)).apply(to: series, at: t0).due == moved.due)
        var renamed = series
        renamed.title = "Walk"
        #expect(try #require(Command.update(series, to: renamed)).apply(to: series, at: t0).title == "Walk")
    }

    @Test("Occurrence records: plain completion and reopening, but no delete, no dateless move")
    func occurrenceRecords() throws {
        let record = task(TaskServerFacts(seriesID: "s", occurrenceDate: day))
        #expect(record.isOccurrence && record.canChangeCompletion && record.canChangeDue && !record.canDelete)
        #expect(try Command.complete(record, at: t0).apply(to: record, at: t0).completedAt == t0)
        #expect(throws: CommandError.unsupported("t", .occurrenceDelete)) {
            try Command.delete(record).apply(to: record, at: t0)
        }
        var skipped = task(TaskServerFacts(seriesID: "s", occurrenceDate: day, isSkipped: true))
        skipped.completedAt = t0
        // Issue #221: a skipped record reopens as an open occurrence of its date.
        #expect(skipped.canChangeCompletion)
        #expect(try #require(Command.uncomplete(skipped)).apply(to: skipped, at: t0).completedAt == nil)
        let legacy = task(TaskServerFacts(seriesID: "s"))
        #expect(!legacy.canChangeDue)
        var moved = legacy
        moved.due = nil
        #expect(throws: CommandError.unsupported("t", .occurrenceWithoutDateDueChange)) {
            try #require(Command.update(legacy, to: moved)).apply(to: legacy, at: t0)
        }
    }

    @Test("Notes that are a document, and encrypted values, are read-only")
    func readOnlyValues() throws {
        let document = task(TaskServerFacts(hasNoteDocument: true), notes: "Projection")
        var edited = document
        edited.notes = "Plain text"
        #expect(throws: CommandError.unsupported("t", .noteDocument)) {
            try #require(Command.update(document, to: edited)).apply(to: document, at: t0)
        }
        let secret = task(title: "enc:v1:AAEC", notes: "enc:v1:BBEC")
        var renamed = secret
        renamed.title = "Plain"
        #expect(throws: CommandError.unsupported("t", .encryptedValue)) {
            try #require(Command.update(secret, to: renamed)).apply(to: secret, at: t0)
        }
        var noted = secret
        noted.notes = nil
        #expect(throws: CommandError.unsupported("t", .encryptedValue)) {
            try #require(Command.update(secret, to: noted)).apply(to: secret, at: t0)
        }
    }

    @Test("A create over a tombstone restores the stored task, facts included")
    func restoreKeepsStoredValues() throws {
        var stored = task(TaskServerFacts(recurrence: "every day", hasNoteDocument: true), notes: "Newer")
        stored.deletedAt = t0
        let snapshot = task(notes: "Older")
        let restored = try Command.create(id: "c", task: snapshot).apply(to: stored, at: t0)
        #expect(restored.notes == "Newer")
        #expect(restored.serverFacts == stored.serverFacts)
        #expect(!restored.isDeleted)
    }

    @Test("Reminder anchors: 09:00 for a date, local wall time, a zoned instant, DST gaps")
    func reminderAnchors() throws {
        let calendar = berlin()
        // 2026-03-11 09:00 CET = 08:00Z.
        #expect(Due.allDay(day).reminderAnchor(in: calendar) == Date(timeIntervalSince1970: 1_773_216_000))
        // Floating 09:30 is read in the device's zone.
        #expect(
            Due.floating(day, hour: 9, minute: 30).reminderAnchor(in: calendar)
                == Date(timeIntervalSince1970: 1_773_217_800))
        // Zoned: its own instant, whatever the device's zone (10:00 New York EDT = 14:00Z).
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        #expect(
            Due.zoned(CalendarDay(year: 2026, month: 3, day: 14), hour: 10, timeZone: newYork)
                .reminderAnchor(in: calendar) == Date(timeIntervalSince1970: 1_773_496_800))
        // 02:30 on 29 March 2026 does not exist in Berlin: the first instant after the gap
        // (03:00 CEST = 01:00Z).
        #expect(
            Due.floating(CalendarDay(year: 2026, month: 3, day: 29), hour: 2, minute: 30)
                .reminderAnchor(in: calendar) == Date(timeIntervalSince1970: 1_774_746_000))
        #expect(
            Due(date: day, time: WallTime(hour: 9), timeZoneIdentifier: "Nowhere/Unknown").reminderAnchor(in: calendar)
                == nil)
    }

    @Test("insufficientScope asks for another token and is not retried")
    func scopeError() {
        #expect(AppError.insufficientScope.requiresSignIn)
        #expect(!AppError.insufficientScope.isTransient)
    }
}
