import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// The muted line under a task row's title: the start of the notes as plain text
/// (owner decision of 2026-12-11).
@Suite("NotesPreview")
struct NotesPreviewTests {
    @Test("No notes, empty notes and notes of markup only have no preview")
    func nothingToShow() {
        #expect(NotesPreview.text(for: nil) == nil)
        #expect(NotesPreview.text(for: "") == nil)
        #expect(NotesPreview.text(for: " \n\t\n ") == nil)
        #expect(NotesPreview.text(for: "---\n\n```\n```\n***") == nil)
        #expect(NotesPreview.text(for: "#\n>\n- ") == nil)
    }

    @Test("Line breaks and runs of spaces become one space")
    func oneLine() {
        #expect(NotesPreview.text(for: "Picnic by the lake\nVisit the flea market\r\n\r\nBake   bread")
            == "Picnic by the lake Visit the flea market Bake bread")
        #expect(NotesPreview.text(for: "  one\ttwo  ") == "one two")
    }

    @Test(
        "Markdown markup is dropped and its words stay",
        arguments: [
            ("# Shopping list", "Shopping list"),
            ("### Shopping list ###", "Shopping list"),
            ("> quoted **twice**", "quoted twice"),
            ("- one\n* two\n+ three", "one two three"),
            ("1. first\n2) second", "first second"),
            ("- [ ] open\n- [x] done", "open done"),
            ("> - [ ] ## nested", "nested"),
            ("**bold** and *italic* and __bold__ and _italic_", "bold and italic and bold and italic"),
            ("~~gone~~ and `code`", "gone and code"),
            ("```swift\nlet a = 1\n```", "let a = 1"),
            ("See [the offers](https://example.com/a_b) now", "See the offers now"),
            ("See [the **offers**][ref] now", "See the offers now"),
            ("![a photo](https://example.com/p.png) of it", "a photo of it"),
            // A mail address shows without its scheme, as in the formatted note.
            ("Mail <mailto:a@example.com> or <https://example.com>", "Mail a@example.com or https://example.com"),
            ("Mail <MAILTO:a@example.com?subject=Hi>", "Mail a@example.com"),
            ("Mail <mailto:?subject=Hi>", "Mail mailto:?subject=Hi"),
            ("one<br>two <b>bold</b>", "one two bold"),
            ("Title\n=====\nText\n-----", "Title Text"),
            ("| a | b |\n|---|:-:|\n| c | d |", "| a | b | | c | d |"),
        ])
    func stripsMarkdown(_ notes: String, _ expected: String) {
        #expect(NotesPreview.text(for: notes) == expected)
    }

    @Test(
        "The user's own characters stay",
        arguments: [
            ("snake_case and file_name.txt", "snake_case and file_name.txt"),
            ("2 * 3 = 6", "2 * 3 = 6"),
            ("a < b and b > a", "a < b and b > a"),
            ("[sic] and [x]", "[sic] and [x]"),
            ("Escaped \\*stars\\* and \\_lines\\_", "Escaped *stars* and _lines_"),
            ("Call 555-0100 - today", "Call 555-0100 - today"),
            ("3.5 kg", "3.5 kg"),
            ("2026 was good", "2026 was good"),
            ("#hashtag stays", "#hashtag stays"),
            ("Wow!", "Wow!"),
        ])
    func keepsPlainText(_ notes: String, _ expected: String) {
        #expect(NotesPreview.text(for: notes) == expected)
    }

    @Test("Long notes are cut between words and end with an ellipsis")
    func truncates() throws {
        let notes = Array(repeating: "word", count: 100).joined(separator: " ")
        let preview = try #require(NotesPreview.text(for: notes))
        #expect(preview.count <= NotesPreview.maximumLength)
        #expect(preview.hasSuffix("word…"))
        #expect(NotesPreview.text(for: "one two three four", maximumLength: 16) == "one two three…")
        // The last space is too far back: cutting there would drop a third of the line.
        #expect(NotesPreview.text(for: "one two three four", maximumLength: 12) == "one two thr…")
        // A word longer than the line is cut where the length ends.
        #expect(NotesPreview.text(for: String(repeating: "a", count: 30), maximumLength: 10) == "aaaaaaaaa…")
        // Exactly the length: nothing is cut, nothing is added.
        #expect(NotesPreview.text(for: "one two three", maximumLength: 13) == "one two three")
    }

    @Test("Only the start of very long notes is read")
    func boundedWork() throws {
        let notes = String(repeating: "- [x] **done**\n", count: 5_000)
        let preview = try #require(NotesPreview.text(for: notes))
        #expect(preview.count <= NotesPreview.maximumLength)
        #expect(preview.hasPrefix("done done done"))
        #expect(preview.hasSuffix("…"))
        // Short text after a long run of markup beyond the scanned start still ends with "…".
        let hidden = "Start\n" + String(repeating: "\n", count: NotesPreview.scannedLength) + "End"
        #expect(NotesPreview.text(for: hidden) == "Start…")
    }

    @Test("A preview that only repeats the title is recognised")
    func duplicates() {
        #expect(NotesPreview.duplicates("Buy milk", title: "Buy milk"))
        #expect(NotesPreview.duplicates("buy  MILK", title: " Buy milk "))
        #expect(NotesPreview.duplicates("Buy milk and…", title: "Buy milk and eggs for the weekend"))
        #expect(!NotesPreview.duplicates("Buy milk today", title: "Buy milk"))
        #expect(!NotesPreview.duplicates("Oat milk, 2 litres", title: "Buy milk"))
        #expect(!NotesPreview.duplicates("…", title: "Buy milk"))
    }
}

@Suite("TaskRowPresentation notes preview")
struct TaskRowNotesPreviewTests {
    static func row(_ task: TaskItem, locale: Locale = Locale(identifier: "en_GB")) -> TaskRowPresentation {
        TaskRowPresentation(
            task: task, projectName: nil, now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar,
            locale: locale)
    }

    static func task(title: String = "Buy milk", notes: String?) -> TaskItem {
        TaskItem(id: "notes-preview", title: title, notes: notes, createdAt: Fixtures.referenceDate)
    }

    @Test("A task without notes has no preview and reads as before")
    func withoutNotes() {
        for notes in [nil, "", "  \n "] as [String?] {
            let row = Self.row(Self.task(notes: notes))
            #expect(row.notesPreview == nil)
            #expect(row.accessibilityLabel == "Buy milk")
        }
    }

    @Test("VoiceOver reads the preview right after the title, in English and German")
    func readingOrder() {
        var task = Self.task(notes: "## Shopping\n- **Oat milk**, 2 litres")
        task.priority = 1
        let english = Self.row(task)
        #expect(english.notesPreview == "Shopping Oat milk, 2 litres")
        #expect(english.accessibilityLabel == "Buy milk, Notes: Shopping Oat milk, 2 litres, Priority 1")
        let german = Self.row(task, locale: Locale(identifier: "de_DE"))
        #expect(german.accessibilityLabel.hasPrefix("Buy milk, Notizen: Shopping Oat milk, 2 litres, "))
    }

    @Test("A preview that only repeats the title is shown but not read")
    func duplicateOfTitle() {
        let row = Self.row(Self.task(notes: "# Buy milk\n"))
        #expect(row.notesPreview == "Buy milk")
        #expect(row.accessibilityLabel == "Buy milk")
    }

    @Test("End-to-end encrypted notes are never shown or read")
    func encryptedNotes() {
        let row = Self.row(Self.task(notes: "enc:v1:bm90ZXM"))
        #expect(row.notesPreview == nil)
        #expect(row.accessibilityLabel == "Buy milk")
    }

    @Test("Notes alone don't make a metadata line")
    func noMetadataLine() {
        #expect(!Self.row(Self.task(notes: "Oat milk")).hasMetadata)
    }

    @Test("The fixture task with notes shows them on one line")
    func fixtureTask() throws {
        let task = try #require(
            Fixtures.sample(.english).tasks.first { $0.id == Fixtures.SampleTask.weekendIdeas.id(.english) })
        #expect(Self.row(task).notesPreview == "Picnic by the lake Visit the flea market Bake bread")
    }
}
