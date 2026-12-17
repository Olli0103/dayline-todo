import Foundation
import Testing
@testable import OpenTodoModel

/// A completion carries the occurrence of a repeating task that the screen showed (C-3), so
/// that a repository never completes the next occurrence with it. Commands stored before
/// they had that field, in the outbox or the undo log, keep working as before.
@Suite("A completion names the occurrence the user saw")
struct CompletionOccurrenceTests {
    private static let at = Date(timeIntervalSince1970: 1_773_223_200)
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let nextWeek = today.adding(days: 7)

    /// A weekly series that stands on `due`.
    private static func series(on due: CalendarDay = today) -> TaskItem {
        var task = TaskItem(id: "series", title: "Synthetic bins", due: .allDay(due), createdAt: at)
        task.serverFacts = TaskServerFacts(recurrence: "every week")
        return task
    }

    @Test("A repeating task's completion names its current occurrence; any other task's names none")
    func builderNamesTheOccurrence() {
        #expect(Command.complete(Self.series(), at: Self.at, id: "c").occurrence == Self.today)
        let plain = TaskItem(id: "plain", title: "Plain", due: .allDay(Self.today), createdAt: Self.at)
        #expect(Command.complete(plain, at: Self.at, id: "c").occurrence == nil)
        #expect(Command.complete(id: "c", taskID: "plain", completedAt: Self.at).occurrence == nil)
        #expect(Command.uncomplete(id: "u", taskID: "plain", previouslyCompletedAt: Self.at).occurrence == nil)
    }

    @Test("A completion stored before it named an occurrence still decodes, without one")
    func oldPayloadDecodes() throws {
        // As this client wrote it before the field existed (JSONEncoder, sorted keys).
        let old = #"{"complete":{"completedAt":794916000,"id":"cmd-complete","taskID":"task-1"}}"#
        let decoded = try JSONDecoder().decode(Command.self, from: Data(old.utf8))
        #expect(decoded == .complete(id: "cmd-complete", taskID: "task-1", completedAt: Self.at))
        #expect(decoded.occurrence == nil)
    }

    @Test("A completion without an occurrence is stored exactly as before")
    func encodingWithoutOccurrenceIsUnchanged() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(Command.complete(id: "cmd-complete", taskID: "task-1", completedAt: Self.at))
        #expect(
            String(decoding: data, as: UTF8.self)
                == #"{"complete":{"completedAt":794916000,"id":"cmd-complete","taskID":"task-1"}}"#)
    }

    @Test("The occurrence survives a Codable round trip and a new ID")
    func occurrenceIsKept() throws {
        let command = Command.complete(Self.series(), at: Self.at, id: "c")
        let decoded = try JSONDecoder().decode(Command.self, from: JSONEncoder().encode(command))
        #expect(decoded == command)
        #expect(decoded.occurrence == Self.today)
        #expect(command.withID("fresh").occurrence == Self.today)
    }

    /// The task as stored when a completion of the series on `today` arrives.
    enum Stored: String, CaseIterable, CustomTestStringConvertible {
        case sameOccurrence, movedOn, seriesCompleted, ruleRemoved, deleted, missing

        var testDescription: String { rawValue }
    }

    @Test("A completion misses its occurrence only when the stored task stands elsewhere", arguments: Stored.allCases)
    func missesOccurrence(stored: Stored) {
        let command = Command.complete(CompletionOccurrenceTests.series(), at: Self.at, id: "c")
        let current: TaskItem?
        switch stored {
        case .sameOccurrence:
            current = Self.series()
        case .movedOn:
            current = Self.series(on: Self.nextWeek)
        case .seriesCompleted:
            var ended = Self.series()
            ended.completedAt = Self.at
            current = ended
        case .ruleRemoved:
            var plain = Self.series()
            plain.serverFacts = TaskServerFacts()
            current = plain
        case .deleted:
            var deleted = Self.series()
            deleted.deletedAt = Self.at
            current = deleted
        case .missing:
            current = nil
        }
        let expected: Bool =
            switch stored {
            case .movedOn, .seriesCompleted, .ruleRemoved: true
            // A task that is gone is left to the write, which reports that.
            case .sameOccurrence, .deleted, .missing: false
            }
        #expect(command.missesOccurrence(of: current) == expected)
        // A completion without an occurrence (an older command, a plain task) never misses.
        #expect(!Command.complete(id: "c", taskID: "series", completedAt: Self.at).missesOccurrence(of: current))
    }
}
