import Foundation
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Notes that go with the task being captured: the text Services › New Task in Dayline
/// sends on the Mac (audit F-20), which Quick Add has no field for. Invented data only.
@Suite("Quick Add: attached notes")
@MainActor
struct QuickAddAttachedNotesTests {
    let repository = makeRepository()
    let store = InMemoryQuickAddDraftStore()

    private var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar) }

    private func makeModel(parsing: (any QuickAddParsing)? = nil) -> (QuickAddModel, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store, parsing: parsing,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, run)
    }

    private static let sent = "Call Anna\nabout the offer\n\n- price\n- date"

    @Test("The created task gets the notes; the next task saved without them has none")
    func savedWithTheTask() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call Anna"
        model.attachNotes(QuickAddNotes(Self.sent))
        #expect(model.attachedNotes == QuickAddNotes(Self.sent))

        #expect(await model.save())
        let saved = try #require(model.lastSaved)
        #expect(saved.task.notes == Self.sent)
        #expect(await repository.task(saved.task.id)?.notes == Self.sent)
        #expect(model.attachedNotes == nil)

        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await model.save())
        let next = try #require(model.lastSaved)
        #expect(next.task.notes == nil)
        #expect(await repository.task(next.task.id)?.notes == nil)
    }

    @Test("Recognised words come from the title only; the notes stay as they were sent")
    func parsingReadsTheTitleOnly() async throws {
        let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        let sent = "Call Anna tomorrow p2\n#Garden every day"
        model.present(in: .inbox)
        model.title = "Call Anna tomorrow p2"
        model.attachNotes(QuickAddNotes(sent))
        await model.parseNow()

        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Call Anna")
        #expect(task.priority == 2)
        #expect(task.due == .allDay(today.adding(days: 1)))
        #expect(task.projectID == nil)
        #expect(task.serverFacts.recurrence == nil)
        #expect(task.notes == sent)
    }

    @Test("Undo removes the task with its notes; redo brings both back")
    func undoAndRedo() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call Anna"
        model.attachNotes(QuickAddNotes(Self.sent))
        #expect(await model.save())
        let saved = try #require(model.lastSaved)

        let inverse = try #require(await model.undo(saved.id))
        #expect(await repository.task(saved.task.id)?.isDeleted ?? true)
        #expect(await model.undo(inverse) != nil)
        let restored = try #require(await repository.task(saved.task.id))
        #expect(!restored.isDeleted)
        #expect(restored.notes == Self.sent)
    }

    @Test("The notes are never stored with the draft")
    func neverStored() throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call Anna"
        model.attachNotes(QuickAddNotes("Call Anna\nabout the offer"))
        let stored = try #require(store.draft)
        #expect(stored.title == "Call Anna")
        let json = try #require(String(data: JSONEncoder().encode(stored), encoding: .utf8))
        #expect(!json.contains("about the offer"))
    }

    @Test("A failed save keeps the notes, and the retry sends them")
    func failedSaveKeepsThem() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        await repository.setFailure(.throwingOnce(.timeout()))
        model.present(in: .inbox)
        model.title = "Call Anna"
        model.attachNotes(QuickAddNotes(Self.sent))
        #expect(await !model.save())
        #expect(model.attachedNotes == QuickAddNotes(Self.sent))

        #expect(await model.save())
        #expect(model.lastSaved?.task.notes == Self.sent)
    }

    @Test("Removing them, discarding the task and ending the model drop the notes")
    func dropped() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call Anna"
        model.attachNotes(QuickAddNotes(Self.sent))
        model.removeAttachedNotes()
        #expect(model.attachedNotes == nil)
        #expect(model.title == "Call Anna", "The title stays")
        #expect(await model.save())
        #expect(model.lastSaved?.task.notes == nil)

        model.present(in: .inbox)
        model.title = "Call Anna"
        model.attachNotes(QuickAddNotes(Self.sent))
        model.discard()
        #expect(model.attachedNotes == nil)

        model.present(in: .inbox)
        model.attachNotes(QuickAddNotes(Self.sent))
        model.invalidate()
        #expect(model.attachedNotes == nil)
        model.attachNotes(QuickAddNotes(Self.sent))
        #expect(model.attachedNotes == nil, "An ended model takes no notes")
    }

    @Test("Notes sent again follow the earlier ones after a blank line; blank ones are none")
    func attachedAgain() {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.attachNotes(QuickAddNotes(" \n "))
        #expect(model.attachedNotes == nil)
        model.attachNotes(QuickAddNotes("First"))
        model.attachNotes(QuickAddNotes("Second\nline"))
        #expect(model.attachedNotes?.text == "First\n\nSecond\nline")
        #expect(model.attachedNotes?.wasShortened == false)
    }

    @Test("Appending notes rechecks the encoded size including the blank line")
    func appendedEscapes() throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        let first = String(repeating: "\"", count: 20_000)
        model.attachNotes(QuickAddNotes(first))
        model.attachNotes(QuickAddNotes(first))
        let notes = try #require(model.attachedNotes)
        #expect(notes.wasShortened)
        #expect(notes.text.hasPrefix(first + "\n\n"))
        #expect(SyncValueSize.encodedBytes(of: notes.text) == SyncValueSize.maximumBytes)
    }

    @Test("Notes are cut to the server's note size, and say so")
    func limit() throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        let almost = String(repeating: "a", count: SharedTaskDraft.maximumNotesBytes - 4)
        model.attachNotes(QuickAddNotes(almost))
        #expect(model.attachedNotes?.wasShortened == false)
        model.attachNotes(QuickAddNotes("More text"))
        let notes = try #require(model.attachedNotes)
        #expect(notes.wasShortened)
        #expect(notes.text.utf8.count == SharedTaskDraft.maximumNotesBytes)
        #expect(notes.text.hasPrefix(almost + "\n\n"))

        let cut = QuickAddNotes("Cut before", wasShortened: true)
        #expect(cut.wasShortened, "Text cut before it came stays cut")
        #expect(cut.text == "Cut before")
    }
}
