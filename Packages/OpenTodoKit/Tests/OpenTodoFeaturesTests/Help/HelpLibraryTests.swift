import Foundation
import Testing
@testable import OpenTodoFeatures

/// How help files are read and searched.
@Suite("Help library")
struct HelpLibraryTests {
    @Test("Every supported block is read")
    func blocks() throws {
        let document = try HelpMarkdown.parse(
            """
            <!-- keywords: one, two words -->

            # A title

            The summary
            on two lines.

            ## A heading

            - First
              goes on
            - Second

            1. One
            2. Two

            | Action | Keys |
            | --- | --- |
            | **New Task** | `⌘N` |

            > [!TIP]
            > Read
            > this.

            `Code` starts this one.
            """)
        #expect(document.title == "A title")
        #expect(document.summary == "The summary on two lines.")
        #expect(document.keywords == ["one", "two words"])
        #expect(
            document.blocks == [
                .heading("A heading"), .bullets(["First goes on", "Second"]), .steps(["One", "Two"]),
                .shortcuts([.init(action: "**New Task**", keys: "`⌘N`")]), .callout(.tip, "Read this."),
                .paragraph("`Code` starts this one."),
            ])
    }

    @Test(
        "What the app can't show is refused",
        arguments: [
            "### Deep", "<b>HTML</b>", "![Image](a.png)", "```\ncode\n```", "> Plain quote", "> [!WARNING]\n> No",
            "| One |\n| --- |\n| a |", "| A | B |\n| a | b |\n| c | d |", "- Dash\n1. Number",
        ])
    func unsupported(_ markdown: String) {
        #expect(throws: HelpFormatError.self) { try HelpMarkdown.parse("# Title\n\nSummary.\n\n\(markdown)") }
    }

    @Test("A title and a summary are required")
    func required() {
        #expect(throws: HelpFormatError.missingTitle) { try HelpMarkdown.parse("Only text.") }
        #expect(throws: HelpFormatError.missingSummary) { try HelpMarkdown.parse("# Title\n\n## Heading") }
    }

    @Test("The interface language decides; anything but German is English")
    func language() {
        #expect(HelpLanguage(locale: Locale(identifier: "de_AT")) == .german)
        #expect(HelpLanguage(locale: Locale(identifier: "en_GB")) == .english)
        #expect(HelpLanguage(locale: Locale(identifier: "fr_FR")) == .english)
    }

    @Test(
        "What people look for comes first",
        arguments: [
            (HelpLanguage.english, "sections", "sections"), (.english, "QUICK entry", "quick-entry"),
            (.english, "api token", "connect-server"), (.english, "recurring", "repeating-tasks"),
            (.english, "favourites", "labs-servers"), (.english, "offline", "sync-and-offline"),
            (.german, "abschnitt", "sections"), (.german, "uberfallig", "plan-dates"),
            (.german, "grosse schrift", "accessibility"), (.german, "papierkorb", "complete-and-undo"),
            (.german, "tastatur", "mac-shortcuts"),
        ])
    func search(_ language: HelpLanguage, _ query: String, _ expected: String) throws {
        let results = try HelpLibrary.bundled(language).search(query)
        #expect(results.first?.id == expected, "\(query): \(results.map(\.id))")
    }

    @Test("Every word must match; a blank or unknown query finds nothing")
    func searchEdges() throws {
        let library = try HelpLibrary.bundled(.english)
        #expect(library.search("  ").isEmpty)
        #expect(library.search("sections zzzz").isEmpty)
        #expect(library.search("sections").map(\.id) == library.search(" SECTIONS ").map(\.id))
    }

    @Test("An excerpt is the text that matched, without Markdown")
    func excerpt() throws {
        let results = try HelpLibrary.bundled(.english).search("geofence")
        #expect(results.map(\.id) == ["reminders"])
        let folding = try #require(
            try HelpLibrary.bundled(.english).search("never synced").first { $0.id == "sections" })
        #expect(folding.excerpt.contains("never synced"))
        #expect(!folding.excerpt.contains("*") && !folding.excerpt.contains("]("))
    }

    @Test("The next article follows the reading order across sections")
    func next() throws {
        let library = try HelpLibrary.bundled(.english)
        #expect(library.next(after: "first-steps")?.id == "connect-server")
        #expect(library.next(after: "find-your-way")?.id == "quick-add")
        #expect(library.next(after: library.articles.last?.id ?? "") == nil)
    }

    @Test("Only links to articles open in the help")
    func links() throws {
        let library = try HelpLibrary.bundled(.english)
        func target(_ link: String) -> String? { URL(string: link).flatMap(library.article(linkedBy:))?.id }
        #expect(target("sections.md") == "sections")
        #expect(target("missing.md") == nil)
        #expect(target("https://dayline-todo.app/sections.md") == nil)
    }

    @Test("VoiceOver hears the names of keys")
    func keys() {
        #expect(HelpKeys.spoken("`⇧⌘N`", in: .english) == "Shift Command N")
        #expect(HelpKeys.spoken("`⌘↩` oder `Leertaste`", in: .german) == "Befehl Zeilenschalter oder Leertaste")
        #expect(HelpKeys.spoken("On the Mac, press `⌘,`.", in: .english) == "On the Mac, press Command Comma.")
        #expect(HelpKeys.spoken("Type `p1`.", in: .english) == nil)
    }
}
