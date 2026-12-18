import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

private func url(_ string: String) -> URL {
    URL(string: string) ?? URL(fileURLWithPath: "/")
}

@Suite("Shared items as a task draft (Share extension)")
struct SharedItemDraftTests {
    @Test("A web page: the page title the share sheet gives is the title, the address the note")
    func safariPage() throws {
        // Safari hands over the address and the page title as the item's content text.
        let draft = try #require(
            SharedTaskDraft(
                items: SharedItems(
                    texts: ["  Release notes for 2.0  "], urls: [url("https://example.com/notes?id=2#top")])))
        #expect(draft.title == "Release notes for 2.0")
        #expect(draft.notes == "https://example.com/notes?id=2#top")
    }

    @Test("The item's own title wins, and the same text is not repeated in the notes")
    func itemTitle() throws {
        let draft = try #require(
            SharedTaskDraft(
                items: SharedItems(
                    texts: ["Release   notes\nfor 2.0"], urls: [url("https://example.com/notes")],
                    title: "Release notes for 2.0")))
        #expect(draft.title == "Release notes for 2.0")
        #expect(draft.notes == "https://example.com/notes")

        let selection = try #require(
            SharedTaskDraft(
                items: SharedItems(
                    texts: ["A quote from the page."], urls: [url("https://example.com/a")], title: "The page")))
        #expect(selection.title == "The page")
        #expect(selection.notes == "A quote from the page.\n\nhttps://example.com/a")
    }

    @Test("Plain text: the first line is the title, the rest the notes")
    func plainText() throws {
        let draft = try #require(
            SharedTaskDraft(items: SharedItems(texts: ["\n\n  Call   the plumber \nabout the kitchen\n\nSoon.\n"])))
        #expect(draft.title == "Call the plumber")
        #expect(draft.notes == "about the kitchen\n\nSoon.")

        let oneLine = try #require(SharedTaskDraft(items: SharedItems(texts: ["Buy stamps"])))
        #expect(oneLine.title == "Buy stamps")
        #expect(oneLine.notes == nil)
    }

    @Test("Text with an address in it keeps the address once")
    func textWithAddress() throws {
        let draft = try #require(
            SharedTaskDraft(
                items: SharedItems(
                    texts: ["Read this\nhttps://example.com/a"],
                    urls: [url("https://example.com/a"), url("https://example.com/b")])))
        #expect(draft.title == "Read this")
        #expect(draft.notes == "https://example.com/a\n\nhttps://example.com/b")
    }

    @Test("Only an address: it is the title without its scheme and the whole note")
    func addressOnly() throws {
        let draft = try #require(
            SharedTaskDraft(items: SharedItems(urls: [url("https://www.example.com/articles/42/?ref=share")])))
        #expect(draft.title == "www.example.com/articles/42")
        #expect(draft.notes == "https://www.example.com/articles/42/?ref=share")

        // An app that shares the address as text.
        let asText = try #require(SharedTaskDraft(items: SharedItems(texts: [" https://example.com/x "])))
        #expect(asText.title == "example.com/x")
        #expect(asText.notes == "https://example.com/x")
    }

    @Test("Files, other schemes, blank texts and repeats are left out")
    func ignored() throws {
        #expect(SharedTaskDraft(items: SharedItems()) == nil)
        #expect(SharedTaskDraft(items: SharedItems(texts: ["  \n "])) == nil)
        #expect(
            SharedTaskDraft(
                items: SharedItems(urls: [URL(fileURLWithPath: "/tmp/a.pdf"), url("mailto:someone@example.com")]))
                == nil)
        // A page title that is just the address is no title.
        let draft = try #require(
            SharedTaskDraft(
                items: SharedItems(
                    texts: ["Same", "Same"], urls: [url("https://example.com/a"), url("https://example.com/a")],
                    title: "https://example.com/a")))
        #expect(draft.title == "Same")
        #expect(draft.notes == "https://example.com/a")
    }

    @Test("A very long first line is shortened at a word; the whole text stays in the notes")
    func longTitle() throws {
        let words = Array(repeating: "word", count: 80).joined(separator: " ")
        let draft = try #require(SharedTaskDraft(items: SharedItems(texts: [words + "\nsecond line"])))
        #expect(draft.title.count <= SharedTaskDraft.maximumTitleLength)
        #expect(draft.title.hasSuffix("word…"))
        #expect(draft.notes == words + "\nsecond line")
    }

    /// Audit 7: they used to be cut to 64,000 UTF-8 bytes without a word (ShareSizeLimitTests).
    @Test("Notes longer than the server's note size are kept whole, and the draft says they are too long")
    func longNotes() throws {
        let body = String(repeating: "ä", count: SharedTaskDraft.maximumNotesBytes)
        let draft = try #require(SharedTaskDraft(items: SharedItems(texts: ["Title\n" + body])))
        #expect(draft.notes == body)
        #expect(draft.fieldsTooLongToSync == [.notes])
        #expect(!draft.canSave)
    }

    @Test("The edited draft is stored trimmed; a blank title cannot be saved")
    func editedDraft() {
        let draft = SharedTaskDraft(title: "  Read later ", notes: " \n ")
        #expect(draft.taskDraft == TaskDraft(title: "  Read later ", notes: nil))
        #expect(draft.canSave)
        #expect(!SharedTaskDraft(title: " ", notes: "https://example.com").canSave)
    }
}

@Suite("Saving a shared task into the App Group queue")
struct ShareQueueTests {
    @Test("Signed in: one create command for the Inbox, for that account, from the share sheet")
    func queued() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "account-7", items: []))
        #expect(container.shareDestination() == .inbox(SharedAccount(id: "account-7")))

        let draft = SharedTaskDraft(title: " Read later ", notes: "https://example.com/a\n")
        let result = try container.queueSharedTask(draft, at: referenceNow, taskID: "task-1", commandID: "command-1")
        let expected = ExtensionCommand(
            id: "command-1", accountID: "account-7",
            action: .create(taskID: "task-1", title: "Read later", notes: "https://example.com/a"),
            issuedAt: referenceNow, source: .share)
        #expect(result == .queued(expected))
        #expect(container.queuedCommands() == [expected])
    }

    @Test("Signed out, or the app never ran: nothing is queued")
    func signedOut() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let draft = SharedTaskDraft(title: "Read later", notes: nil)

        #expect(container.shareDestination() == .signedOut, "No state file: the app has not run")
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .notSignedIn)

        try container.writeState(.signedOut)
        #expect(container.shareDestination() == .signedOut)
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .notSignedIn)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("A state file of another version: open the app first, nothing is queued")
    func otherVersion() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let newer = SharedTodayState(
            account: SharedAccount(id: "account-1"), today: .none, version: ExtensionSchema.version + 1)
        let data = try ExtensionCoder.encode(newer)
        try data.write(to: container.stateFile)

        #expect(container.shareDestination() == .openAppFirst)
        let draft = SharedTaskDraft(title: "A", notes: nil)
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .openAppFirst)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("A blank title is not queued")
    func blankTitle() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let draft = SharedTaskDraft(title: " \n", notes: "x")
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .titleMissing)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Another account signed in while the share sheet was open: nothing is queued for it")
    func accountChanged() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "account-a", items: []))
        guard case let .inbox(shownFor) = container.shareDestination() else {
            Issue.record("Expected an Inbox")
            return
        }
        let draft = SharedTaskDraft(title: "Read this", notes: nil)

        try container.writeState(todayState(account: "account-b", items: []))
        #expect(try container.queueSharedTask(draft, at: referenceNow, shownFor: shownFor) == .accountChanged)
        #expect(container.queuedCommands().isEmpty)

        // Still the same account: queued for it.
        try container.writeState(todayState(account: "account-a", items: [item("t1")]))
        guard case let .queued(command) = try container.queueSharedTask(draft, at: referenceNow, shownFor: shownFor)
        else {
            Issue.record("Expected a queued command")
            return
        }
        #expect(command.accountID == "account-a")
    }
}
