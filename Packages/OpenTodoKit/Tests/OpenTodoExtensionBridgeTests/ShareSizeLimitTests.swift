import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoExtensionBridge

/// A text that encodes to exactly `bytes` bytes as a JSON string, as the server counts a value.
private func encodedText(bytes: Int, of unit: String) -> String {
    let unitBytes = SyncValueSize.encodedBytes(of: unit) - 2
    let content = bytes - 2
    return String(repeating: unit, count: content / unitBytes) + String(repeating: "a", count: content % unitBytes)
}

private let address = URL(string: "https://example.com/article?id=7")!

/// Audit 7: the Share extension accepted notes the server cannot take whole (64,000 UTF-8
/// bytes on import, nothing after an edit; 40,000 quotes are 80,002 bytes as sent). Now the
/// whole draft stays, says it is too long, and is shortened only on purpose; nothing too long
/// is queued.
@Suite("Share: titles and notes at the server's limit (audit 7)")
struct ShareSizeLimitTests {
    // MARK: - Import

    @Test("An abbreviated page title is kept in full even when the host repeats it as the selection")
    func longPageTitle() throws {
        let title = String(repeating: "quote ", count: 12_000) + "end"
        for texts in [[], [title], ["Selection"]] {
            let draft = try #require(SharedTaskDraft(items: SharedItems(texts: texts, title: title)))
            let notes = try #require(draft.notes)
            #expect(notes.components(separatedBy: title).count == 2)
            #expect(draft.fieldsTooLongToSync == [.notes])
            if texts == ["Selection"] { #expect(notes.hasSuffix("Selection")) }
        }
    }

    @Test("Shortening cannot put a removed shared address back into edited notes")
    func deletedAddress() throws {
        let text = String(repeating: "a", count: 70_000)
        let draft = SharedTaskDraft(title: "Private", notes: text, addresses: [address])
        let shortened = try #require(draft.shortenedToFit().notes)
        #expect(!shortened.contains(address.absoluteString))
        #expect(SyncValueSize.encodedBytes(of: shortened) == SyncValueSize.maximumBytes)
    }

    @Test("Mac Services also bounds Quick Entry notes after JSON escaping")
    func serviceEscapes() throws {
        let quotes = String(repeating: "\"", count: 40_000)
        let draft = try #require(ServiceTaskDraft(text: "Task\n" + quotes))
        let notes = try #require(draft.notes)
        #expect(draft.notesWereShortened)
        #expect(SyncValueSize.fits(notes))
        #expect(!SyncValueSize.fits(notes + "\""))
    }

    @Test("Shared notes are kept whole, however long, and a draft over the limit says so and cannot be saved")
    func importKeepsEverything() throws {
        let quotes = String(repeating: "\"", count: 40_000)
        let draft = try #require(SharedTaskDraft(items: SharedItems(texts: ["Quotes\n" + quotes], urls: [address])))
        #expect(draft.title == "Quotes")
        #expect(draft.notes == quotes + "\n\n" + address.absoluteString)
        #expect(draft.addresses == [address])
        #expect(draft.fieldsTooLongToSync == [.notes])
        #expect(!draft.canSave)

        let long = String(repeating: "ä", count: 100_000)
        let longDraft = try #require(SharedTaskDraft(items: SharedItems(texts: ["Title\n" + long])))
        #expect(longDraft.notes == long, "Not cut at 64,000 bytes any more")
        #expect(longDraft.fieldsTooLongToSync == [.notes])
    }

    @Test(
        "Shared notes of 65,536 bytes as sent can be saved, 65,537 cannot",
        arguments: ["\"", "\\", "\n", "😀", "https://example.com/a/b\n"], [65_536, 65_537])
    func importAtTheLimit(unit: String, bytes: Int) throws {
        // The notes as the draft stores them: trimmed, as the shared text's lines after the title.
        let notes = "x" + encodedText(bytes: bytes - 2, of: unit) + "x"
        #expect(SyncValueSize.encodedBytes(of: notes) == bytes)
        let draft = try #require(SharedTaskDraft(items: SharedItems(texts: ["Title\n" + notes])))
        #expect(draft.notes == notes)
        #expect(draft.canSave == (bytes <= 65_536))
    }

    // MARK: - Editing

    @Test("An edited title or notes is checked as it will be sent: trimmed, every escape counted")
    func edited() {
        let fits = encodedText(bytes: 65_536, of: "\\")
        // Line breaks inside the text count twice; at its ends they are trimmed away.
        let over = "ab" + encodedText(bytes: 65_535, of: "\n")
        #expect(SyncValueSize.encodedBytes(of: over) == 65_537)
        #expect(SharedTaskDraft(title: "T", notes: "\n\n" + encodedText(bytes: 65_536, of: "\\") + "\n").canSave)
        #expect(SharedTaskDraft(title: " \n" + fits + "  ", notes: " " + fits + "\n").fieldsTooLongToSync.isEmpty)
        #expect(SharedTaskDraft(title: " \n" + fits + "  ", notes: " " + fits + "\n").canSave)
        #expect(SharedTaskDraft(title: over, notes: nil).fieldsTooLongToSync == [.title])
        #expect(SharedTaskDraft(title: "T", notes: over).fieldsTooLongToSync == [.notes])
        #expect(SharedTaskDraft(title: over, notes: over).fieldsTooLongToSync == [.title, .notes])
        #expect(!SharedTaskDraft(title: "T", notes: over).canSave)
    }

    // MARK: - Shortening on purpose

    @Test("Shorten to Fit keeps the notes' beginning and the shared address, and the result can be saved")
    func shortenNotes() throws {
        let quotes = String(repeating: "\"", count: 40_000)
        let draft = try #require(SharedTaskDraft(items: SharedItems(texts: ["Quotes\n" + quotes], urls: [address])))
        let shortened = draft.shortenedToFit()
        let notes = try #require(shortened.notes)
        #expect(shortened.title == "Quotes")
        #expect(notes.hasSuffix("\n\n" + address.absoluteString))
        #expect(notes.hasPrefix(String(repeating: "\"", count: 32_000)))
        #expect(SyncValueSize.fits(notes))
        // As long as it can be: one more quote would not fit.
        #expect(SyncValueSize.encodedBytes(of: notes) > SyncValueSize.maximumBytes - 2)
        #expect(shortened.fieldsTooLongToSync.isEmpty)
        #expect(shortened.canSave)
        #expect(shortened.addresses == [address])
    }

    @Test("An address still in the shortened beginning is not added again")
    func shortenKeepsAnAddressOnce() throws {
        let text = address.absoluteString + "\n" + String(repeating: "\\", count: 40_000)
        let draft = SharedTaskDraft(title: "Read", notes: text, addresses: [address])
        let notes = try #require(draft.shortenedToFit().notes)
        #expect(notes.components(separatedBy: address.absoluteString).count == 2)
        #expect(notes.hasPrefix(address.absoluteString + "\n\\\\"))
        #expect(SyncValueSize.fits(notes))
    }

    @Test("Shorten to Fit cuts emoji and letters with accents only between characters")
    func shortenWholeCharacters() throws {
        let family = "👩‍👩‍👧"
        let draft = SharedTaskDraft(title: "Family", notes: String(repeating: family, count: 4_000))
        let notes = try #require(draft.shortenedToFit().notes)
        #expect(notes.allSatisfy { $0 == Character(family) })
        #expect(SyncValueSize.fits(notes))
        #expect(!SyncValueSize.fits(notes + family))
    }

    @Test("Shorten to Fit makes a pasted title one shared title, and leaves what fits as it is")
    func shortenTitle() {
        let words = Array(repeating: "\"word\"", count: 20_000).joined(separator: " ")
        let draft = SharedTaskDraft(title: words, notes: "Short notes")
        #expect(draft.fieldsTooLongToSync == [.title])
        let shortened = draft.shortenedToFit()
        #expect(shortened.title.count <= SharedTaskDraft.maximumTitleLength)
        #expect(shortened.title.hasSuffix("\"word\"…"))
        #expect(shortened.notes == "Short notes")
        #expect(shortened.canSave)

        let fitting = SharedTaskDraft(title: "Fine", notes: "Also fine", addresses: [address])
        #expect(fitting.shortenedToFit() == fitting)
    }

    @Test("A title of a few huge characters is cut to whole ones that fit, with …")
    func shortenHugeCharacters() {
        // One character: a letter with 20,000 combining accents (40,001 bytes).
        let huge = "e" + String(repeating: "\u{301}", count: 20_000)
        let draft = SharedTaskDraft(title: huge + huge, notes: nil)
        #expect(draft.fieldsTooLongToSync == [.title])
        let shortened = draft.shortenedToFit()
        #expect(shortened.title == huge + "…")
        #expect(shortened.canSave)
    }

    // MARK: - The final write

    @Test("An older draft can be repaired only once, for the current account and before retirement")
    func reviseLegacyShare() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let large = String(repeating: "\"", count: 40_000)
        let original = ExtensionCommand(
            accountID: "A", action: .create(taskID: "t", title: "Title", notes: large),
            issuedAt: referenceNow, source: .share)
        try container.enqueue(original)
        let valid = SharedTaskDraft(title: " Edited ", notes: " Short ")
        let invalid = SharedTaskDraft(title: "Edited", notes: large)
        #expect(try !container.reviseShare(original, for: "B", with: valid))
        #expect(try !container.reviseShare(original, for: "A", with: invalid))
        #expect(container.queuedCommands() == [original])
        #expect(try container.reviseShare(original, for: "A", with: valid))
        #expect(try !container.reviseShare(original, for: "A", with: SharedTaskDraft(title: "Late", notes: nil)))
        var expected = original
        expected.action = .create(taskID: "t", title: "Edited", notes: "Short")
        #expect(container.queuedCommands() == [expected])
        container.removeCommand(original.id)
        #expect(throws: (any Error).self) { try container.reviseShare(original, for: "A", with: valid) }
        #expect(container.queuedCommands().isEmpty)

        try container.enqueue(original)
        try container.retire("A") { _ in true }
        #expect(try !container.reviseShare(original, for: "A", with: valid))
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Saving a draft too long to sync queues nothing and says which text is too long")
    func queueRefusesTooLong() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "account-7", items: []))

        let over = encodedText(bytes: 65_537, of: "\"")
        #expect(
            try container.queueSharedTask(SharedTaskDraft(title: "T", notes: over), at: referenceNow)
                == .tooLong([.notes]))
        #expect(
            try container.queueSharedTask(SharedTaskDraft(title: over, notes: over), at: referenceNow)
                == .tooLong([.title, .notes]))
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("At the limit, the whole title and notes are queued, with every quote, emoji, backslash and address")
    func queueAtTheLimit() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "account-7", items: []))

        let title = encodedText(bytes: 65_536, of: "Zeile \"zitiert\" \\ 😀 ")
        let notes = encodedText(bytes: 65_536, of: "\"x\" \\ 😀 \(address.absoluteString)\n")
        let result = try container.queueSharedTask(
            SharedTaskDraft(title: title, notes: notes), at: referenceNow, taskID: "task-1", commandID: "command-1")
        guard case let .queued(command) = result, case let .create(_, queuedTitle, queuedNotes) = command.action else {
            Issue.record("Expected a queued task, got \(result)")
            return
        }
        #expect(queuedTitle == title)
        #expect(queuedNotes == notes)
        #expect(command.fieldsTooLongToSync.isEmpty)
        // The queue file keeps it whole.
        #expect(container.queuedCommands() == [command])
    }

    /// The A1 contract comes first: a sheet whose account signed out keeps its draft as
    /// `.notSignedIn`, whatever its size.
    @Test("A too-long draft for a retired or changed account is still refused for the account first")
    func accountBeforeSize() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let draft = SharedTaskDraft(title: "T", notes: String(repeating: "\"", count: 40_000))

        try container.writeState(todayState(account: "B", items: []))
        #expect(
            try container.queueSharedTask(draft, at: referenceNow, shownFor: SharedAccount(id: "A")) == .accountChanged)

        try container.writeState(todayState(account: "A", items: []))
        try container.retire("A") { _ in true }
        #expect(
            try container.queueSharedTask(draft, at: referenceNow, shownFor: SharedAccount(id: "A")) == .notSignedIn)
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .notSignedIn)
        #expect(container.queuedCommands().isEmpty)
    }

    // MARK: - Commands queued by an earlier build

    @Test("A task queued by an earlier build says which text is too long, as the intake will store it")
    func earlierCommands() {
        let quotes = String(repeating: "\"", count: 40_000)
        let tooLong = ExtensionCommand(
            accountID: "A", action: .create(taskID: "t1", title: " Quotes ", notes: quotes + "\n"),
            issuedAt: referenceNow,
            source: .share)
        #expect(tooLong.fieldsTooLongToSync == [.notes])

        let fits = encodedText(bytes: 65_536, of: "\"")
        let atLimit = ExtensionCommand(
            accountID: "A", action: .create(taskID: "t2", title: "\n" + fits + " ", notes: " \n" + fits + "\n"),
            issuedAt: referenceNow, source: .share)
        #expect(atLimit.fieldsTooLongToSync.isEmpty)

        let titleOver = ExtensionCommand(
            accountID: "A", action: .create(taskID: "t3", title: fits + "a", notes: nil), issuedAt: referenceNow,
            source: .share)
        #expect(titleOver.fieldsTooLongToSync == [.title])

        let completion = ExtensionCommand(
            accountID: "A", action: .complete("t1"), issuedAt: referenceNow, source: .widget)
        #expect(completion.fieldsTooLongToSync.isEmpty)
    }
}

// The Share extension's own model (compiled in through the link ShareModel.swift): Apple only.
#if os(iOS) || os(macOS)
/// A share sheet that hands over one text and one address, and counts how it was closed.
private final class LongShareSheet: NSExtensionContext {
    let text: String
    private(set) var completions = 0

    init(text: String) {
        self.text = text
        super.init()
    }

    override var inputItems: [Any] {
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: text)
        item.attachments = [NSItemProvider(object: address as NSURL)]
        return [item]
    }

    override func completeRequest(returningItems items: [Any]?, completionHandler: ((Bool) -> Void)? = nil) {
        completions += 1
    }

    override func cancelRequest(withError error: any Error) {}
}

@Suite("Share sheet: a draft too long to sync (audit 7)")
@MainActor
struct ShareModelSizeTests {
    @Test("Opened with 40,000 quotes: all of it stays, Save is off, and Shorten to Fit makes it savable")
    func shareTooLong() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let quotes = String(repeating: "\"", count: 40_000)
        let sheet = LongShareSheet(text: "Quotes\n" + quotes)
        let model = ShareModel(context: sheet, container: container)
        await model.load()

        #expect(model.phase == .editing)
        #expect(model.notes == quotes + "\n\n" + address.absoluteString)
        #expect(model.fieldsTooLong == [.notes])
        #expect(!model.canSave)
        #expect(model.canShorten)
        #expect(
            model.draftText == "Quotes\n\n" + quotes + "\n\n" + address.absoluteString, "Copy Text copies all of it")
        model.save()
        #expect(container.queuedCommands().isEmpty)
        #expect(!model.saveFailed)
        #expect(sheet.completions == 0)

        model.shortenToFit()
        #expect(model.fieldsTooLong.isEmpty)
        #expect(!model.canShorten)
        #expect(model.canSave)
        #expect(model.notes.hasSuffix("\n\n" + address.absoluteString))
        let shortened = model.notes
        model.save()
        guard case let .create(_, _, notes) = container.queuedCommands().first?.action else {
            Issue.record("Expected a queued task")
            return
        }
        #expect(notes == shortened)
        #expect(sheet.completions == 1)
    }

    @Test("An edit that makes the draft too long turns Save off; one that shortens it turns it on again")
    func editing() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let model = ShareModel(context: LongShareSheet(text: "Read later"), container: container)
        await model.load()
        #expect(model.canSave)
        #expect(!model.canShorten)

        // A paste into the notes: 65,537 bytes as sent, though fewer UTF-8 bytes.
        let pasted = encodedText(bytes: 65_537, of: "\\")
        model.notes = pasted
        #expect(model.fieldsTooLong == [.notes])
        #expect(!model.canSave)
        model.save()
        #expect(container.queuedCommands().isEmpty)
        #expect(model.notes == pasted, "Nothing is cut without the user")

        model.notes.removeLast()
        #expect(model.fieldsTooLong.isEmpty)
        #expect(model.canSave)

        model.title = encodedText(bytes: 65_537, of: "😀")
        #expect(model.fieldsTooLong == [.title])
        #expect(!model.canSave)
    }
}
#endif
