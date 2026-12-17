import Foundation
import Testing
@testable import OpenTodoExtensionBridge

/// Text another Mac app sends through Services › New Task in Dayline (audit F-20): Quick Entry
/// opens with its first line as the title, as the Share extension makes one, and the whole
/// text goes into the task's notes.
@Suite("Text from the Services menu as a Quick Add title and notes")
struct ServiceTaskDraftTests {
    @Test("One line is the title and the notes")
    func oneLine() throws {
        let draft = try #require(ServiceTaskDraft(text: "  Call Anna \t about the offer \n"))
        #expect(draft.title == "Call Anna about the offer")
        #expect(draft.notes == "Call Anna \t about the offer")
        #expect(!draft.notesWereShortened)
        #expect(ServiceTaskDraft(text: "Größe ändern")?.title == "Größe ändern")
    }

    @Test("Of several lines the first is the title; the notes keep every line as it was")
    func severalLines() throws {
        let text = "\n\n  Call Anna\nabout the offer\n\n- price\n  - per seat\n- date\n"
        let draft = try #require(ServiceTaskDraft(text: text))
        #expect(draft.title == "Call Anna")
        #expect(draft.notes == "Call Anna\nabout the offer\n\n- price\n  - per seat\n- date")
        #expect(!draft.notesWereShortened)
    }

    @Test("The title is the Share extension's for the same text")
    func sameTitleAsShare() throws {
        for text in ["Call Anna\nabout the offer", "https://example.com/article/", "  \n Größe \t ändern \n"] {
            let share = try #require(SharedTaskDraft(items: SharedItems(texts: [text])))
            #expect(ServiceTaskDraft(text: text)?.title == share.title)
        }
    }

    @Test("A very long first line is shortened at a word; the notes keep it whole")
    func longFirstLine() throws {
        let words = Array(repeating: "word", count: 80).joined(separator: " ")
        let draft = try #require(ServiceTaskDraft(text: words + "\nsecond line"))
        #expect(draft.title.count <= SharedTaskDraft.maximumTitleLength)
        #expect(draft.title.hasSuffix("word…"))
        #expect(draft.notes == words + "\nsecond line")
        #expect(!draft.notesWereShortened)
    }

    @Test("Text past the server's note size is cut at a whole character, and says so")
    func pastTheNotesLimit() throws {
        let body = String(repeating: "ä", count: SharedTaskDraft.maximumNotesBytes)
        let draft = try #require(ServiceTaskDraft(text: "Title\n" + body))
        #expect(draft.title == "Title")
        #expect(draft.notes.hasPrefix("Title\nää"))
        #expect(draft.notes.utf8.count <= SharedTaskDraft.maximumNotesBytes)
        #expect(draft.notes.utf8.count > SharedTaskDraft.maximumNotesBytes - 2)
        #expect(draft.notesWereShortened)

        // Exactly at the limit nothing is cut.
        let fits = "T" + String(repeating: "a", count: SharedTaskDraft.maximumNotesBytes - 1)
        #expect(ServiceTaskDraft(text: fits)?.notes == fits)
        #expect(ServiceTaskDraft(text: fits)?.notesWereShortened == false)
    }

    @Test("Blank text makes no task", arguments: ["", "   ", "\n\t\n", "\r\n\r\n"])
    func blank(text: String) {
        #expect(ServiceTaskDraft(text: text) == nil)
    }

    @Test("Windows and old Mac line ends are line breaks: none is left in the title or the notes")
    func lineEnds() throws {
        let windows = try #require(ServiceTaskDraft(text: "Call Anna\r\nabout the offer\r\n\r\nThanks\r\n"))
        #expect(windows.title == "Call Anna")
        #expect(windows.notes == "Call Anna\nabout the offer\n\nThanks")

        let classic = try #require(ServiceTaskDraft(text: "\rCall Anna\rabout the offer"))
        #expect(classic.title == "Call Anna")
        #expect(classic.notes == "Call Anna\nabout the offer")
    }

    @Test("Notes are cut to the limit, whole characters only, and say whether they were")
    func limitedNotes() {
        #expect(SharedTaskDraft.limitedNotes("Short") == ("Short", false))
        let long = String(repeating: "€", count: SharedTaskDraft.maximumNotesBytes)
        let (notes, wasShortened) = SharedTaskDraft.limitedNotes(long)
        #expect(wasShortened)
        #expect(notes.utf8.count <= SharedTaskDraft.maximumNotesBytes)
        #expect(notes.allSatisfy { $0 == "€" })
    }
}
