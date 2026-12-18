import Foundation
import OpenTodoModel

// The Share extension's logic ("Save as task", WP-51; docs/architecture.md, "Widgets and
// extensions"): what the share sheet hands over becomes an Inbox task draft, and saving it
// queues one ``ExtensionCommand`` for the signed-in account. The extension itself only reads
// the share sheet's items and shows the draft; it has no credentials, no network and no
// database, like the widget.

/// What the share sheet hands the Share extension, collected from its items: plain texts,
/// web addresses and the title the sharing app gives the item.
///
/// Safari, for example, hands over the page's address and its title (as the item's content
/// text); Notes or Mail hand over the selected text.
public struct SharedItems: Hashable, Sendable {
    /// Plain texts in the order the share sheet gave them (the item's content text first).
    public var texts: [String]
    /// Addresses in the order the share sheet gave them. Only `http` and `https` addresses
    /// are used; files and other schemes are ignored.
    public var urls: [URL]
    /// The item's own title, when the sharing app gives one.
    public var title: String?

    public init(texts: [String] = [], urls: [URL] = [], title: String? = nil) {
        self.texts = texts
        self.urls = urls
        self.title = title
    }
}

/// A new Inbox task made from shared items: a title and notes, both editable before saving.
///
/// - **Title:** the item's title (Safari: the page title), else the first line of the shared
///   text, else the address without its scheme (`example.com/article`). Runs of white space
///   become one space. A title longer than ``maximumTitleLength`` is shortened at a word with
///   "…", and the whole text stays in the notes.
/// - **Notes:** the shared text without the line used as the title, then each address on a
///   line of its own (unless the text already contains it). At most ``maximumNotesBytes``.
/// - A text that is only a web address counts as an address.
public struct SharedTaskDraft: Hashable, Sendable {
    /// The longest title taken from shared text, in characters.
    public static let maximumTitleLength = 200
    /// The longest notes, in UTF-8 bytes: the server keeps a note of at most 64 KB
    /// (docs/server-contract.md, "Task fields").
    public static let maximumNotesBytes = 64_000

    public var title: String
    public var notes: String?

    public init(title: String, notes: String?) {
        self.title = title
        self.notes = notes
    }

    /// The draft for `items`; `nil` when they hold neither text nor a web address.
    public init?(items: SharedItems) {
        guard let (title, body) = Self.titleAndBody(of: items) else { return nil }
        self.title = title
        self.notes = body.isEmpty ? nil : Self.prefix(body, maximumUTF8Bytes: Self.maximumNotesBytes)
    }

    /// The title for `items` and the text for their notes, before the notes are cut to
    /// ``maximumNotesBytes``; `nil` when they hold neither text nor a web address.
    static func titleAndBody(of items: SharedItems) -> (title: String, body: String)? {
        var urls: [URL] = []
        var texts: [String] = []
        func addURL(_ url: URL) {
            guard Self.isWebURL(url), !urls.contains(where: { $0.absoluteString == url.absoluteString }) else {
                return
            }
            urls.append(url)
        }
        for url in items.urls { addURL(url) }
        for text in items.texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let url = Self.webURL(fromText: trimmed) {
                addURL(url)
            } else if !texts.contains(trimmed) {
                texts.append(trimmed)
            }
        }

        var bodyLines = texts.joined(separator: "\n\n").components(separatedBy: .newlines)
        let title: String
        var titleWasShortened = false
        if let itemTitle = Self.oneLine(items.title ?? ""), !itemTitle.isEmpty, Self.webURL(fromText: itemTitle) == nil
        {
            (title, titleWasShortened) = Self.shortened(itemTitle)
            // Safari repeats the page title as the content text: not again in the notes.
            if texts.count == 1, Self.oneLine(texts[0]) == itemTitle { bodyLines = [] }
        } else if let index = bodyLines.firstIndex(where: { !Self.isBlank($0) }) {
            (title, titleWasShortened) = Self.shortened(Self.oneLine(bodyLines[index]) ?? "")
            if !titleWasShortened { bodyLines.removeSubrange(...index) }
        } else if let url = urls.first {
            (title, titleWasShortened) = Self.shortened(Self.displayAddress(url))
        } else {
            return nil
        }

        var body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // Every address the text does not already hold, below it; so a title made from an
        // address that had to be shortened still has the whole address in the notes.
        let missingURLs = urls.map(\.absoluteString).filter { !body.contains($0) }
        if !missingURLs.isEmpty {
            body += (body.isEmpty ? "" : "\n\n") + missingURLs.joined(separator: "\n")
        }
        return (title, body)
    }

    /// The draft as the app stores it (title and notes trimmed; empty notes are none).
    public var taskDraft: TaskDraft {
        let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        return TaskDraft(title: title, notes: notes?.isEmpty == false ? notes : nil)
    }

    /// Can be saved: the title is not blank.
    public var canSave: Bool { taskDraft.canSave }

    // MARK: - Text rules

    static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return url.host?.isEmpty == false
    }

    /// The text as an address, when it is a single `http` or `https` address and nothing else.
    static func webURL(fromText text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }), let url = URL(string: text),
            isWebURL(url)
        else { return nil }
        return url
    }

    /// `example.com/article`: the address without scheme, query and fragment, and without a
    /// trailing slash.
    static func displayAddress(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        let host = components?.host ?? url.absoluteString
        var path = components?.path ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    /// The text on one line: every run of white space (new lines included) becomes one space.
    /// `nil` for blank text.
    static func oneLine(_ text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The title, shortened at a word boundary with "…" when it is longer than
    /// ``maximumTitleLength``; whether it was shortened.
    static func shortened(_ title: String) -> (String, Bool) {
        guard title.count > maximumTitleLength else { return (title, false) }
        let limit = title.index(title.startIndex, offsetBy: maximumTitleLength - 1)
        var cut = String(title[..<limit])
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > maximumTitleLength / 2 {
            cut = String(cut[..<space])
        }
        return (cut.trimmingCharacters(in: .whitespaces) + "…", true)
    }

    /// The longest prefix of `text` of at most `maximumUTF8Bytes` bytes, whole characters only.
    static func prefix(_ text: String, maximumUTF8Bytes: Int) -> String {
        guard text.utf8.count > maximumUTF8Bytes else { return text }
        var bytes = 0
        var end = text.startIndex
        for index in text.indices {
            let size = text[index].utf8.count
            if bytes + size > maximumUTF8Bytes { break }
            bytes += size
            end = text.index(after: index)
        }
        return String(text[..<end])
    }
}

/// Where the Share extension can save, from the app's state file in the App Group folder.
public enum ShareDestination: Hashable, Sendable {
    /// The Inbox of the signed-in account.
    case inbox(SharedAccount)
    /// No account is signed in on this device (or the app has not run since it was
    /// installed): nothing is queued for nobody. The extension says to open OpenTodo and sign in.
    case signedOut
    /// The app's state file is of another version or damaged (the app and the extension come
    /// from different builds during an update): the extension says to open OpenTodo first.
    case openAppFirst
}

/// The outcome of saving a shared task.
public enum ShareSaveResult: Hashable, Sendable {
    /// Queued for the app, which stores it in the account's Inbox and sends it.
    case queued(ExtensionCommand)
    /// Nothing was queued: see ``ShareDestination``.
    case notSignedIn
    case openAppFirst
    /// Nothing was queued: the title is blank.
    case titleMissing
    /// Nothing was queued: another account is signed in now than the one the share sheet
    /// opened for (issue #60). A task written for one account's Inbox never goes to another's.
    case accountChanged
}

extension SharedContainer {
    /// Where a shared task would go now. An account that signed out on this device
    /// (``isRetired(_:)``) is signed out here too, also while its last Today state is still
    /// in the folder.
    public func shareDestination() -> ShareDestination {
        if let state = readState() {
            guard let account = state.account, !isRetired(account.id) else { return .signedOut }
            return .inbox(account)
        }
        // No state at all: the app has never written one on this device, so nobody is signed in.
        return FileManager.default.fileExists(atPath: stateFile.path) ? .openAppFirst : .signedOut
    }

    /// Queues `draft` as a new Inbox task for the account signed in now (read again here: the
    /// user may have signed out while the share sheet was open). The task's and the command's
    /// IDs are generated here, so the app's intake recognises a repeat.
    ///
    /// Either the task is queued for good before a sign-out of the account looks at the queue
    /// for the last time, or nothing is queued and the result is ``ShareSaveResult/notSignedIn``
    /// (``SharedContainer/enqueue(_:)``, audit 1): the sheet then keeps the draft.
    /// - Parameter shownFor: the account the share sheet opened for (``shareDestination()``
    ///   then); when another one is signed in by now, nothing is queued. `nil` skips the check.
    public func queueSharedTask(
        _ draft: SharedTaskDraft, at date: Date, shownFor: SharedAccount? = nil, taskID: TaskID = .generate(),
        commandID: CommandID = .generate()
    ) throws -> ShareSaveResult {
        let account: SharedAccount
        switch shareDestination() {
        case let .inbox(signedIn): account = signedIn
        case .signedOut: return .notSignedIn
        case .openAppFirst: return .openAppFirst
        }
        if let shownFor, shownFor != account { return .accountChanged }
        let task = draft.taskDraft
        guard task.canSave else { return .titleMissing }
        let command = ExtensionCommand(
            id: commandID, accountID: account.id,
            action: .create(taskID: taskID, title: task.trimmedTitle, notes: task.notes), issuedAt: date,
            source: .share)
        do {
            try enqueue(command)
        } catch SharedContainerError.accountSignedOut {
            return .notSignedIn
        }
        return .queued(command)
    }
}
