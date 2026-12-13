import Foundation

/// Text added at the end of a task's note without replacing it (issue #321): a pending
/// append, upstream docs/sync.md v1.15.0, "Mergeable documents", rule 5.
///
/// "A plain-text writer that only adds text (the CLI, MCP, `POST …/append`) writes one
/// key of the field family `appends.<append-id>` on a task or a note (an id of 1 to 64
/// of `[A-Za-z0-9_-]`; content, so encrypted on encrypted accounts) holding the Markdown
/// text, and never `description` or `notes_doc`." A device that holds the note's
/// document folds the text in and sets the key to `""`; until then "plain-text readers
/// show a note as its `description` followed by its pending appends in clock order, a
/// blank line between".
public struct NoteAppend: Hashable, Sendable, Identifiable {
    /// The append ID, the part of the field name after `appends.`.
    public var id: String
    /// The Markdown text.
    public var text: String
    /// `true` while it is only on this device (queued, not confirmed by the server).
    public var isPending: Bool

    public init(id: String, text: String, isPending: Bool) {
        self.id = id
        self.text = text
        self.isPending = isPending
    }

    /// The field family prefix.
    public static let fieldPrefix = "appends."

    /// The most text one append holds, in characters (upstream internal/httpapi/notes.go
    /// v1.15.0, `MaxNoteText`, the append route's limit).
    public static let maximumLength = 20_000

    /// The field name of an append ID.
    public static func field(_ id: String) -> String { fieldPrefix + id }

    /// A new append ID: 1 to 64 of `[A-Za-z0-9_-]`.
    public static func generateID() -> String {
        UUID().uuidString.lowercased()
    }

    /// Whether `id` is a valid append ID.
    public static func isValidID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count)
            && id.unicodeScalars.allSatisfy { scalar in
                scalar.isASCII
                    && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
            }
    }

    /// The text to append, or why it cannot be: blank text is refused, as the append route
    /// refuses it, and text longer than ``maximumLength``.
    public static func validated(_ text: String) throws(NoteAppendError) -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .emptyText }
        guard text.count <= maximumLength else { throw .tooLong }
        return text
    }
}

/// Why text cannot be added to a note.
public enum NoteAppendError: Error, Hashable, Sendable {
    /// Nothing to add.
    case emptyText
    /// More than ``NoteAppend/maximumLength`` characters.
    case tooLong
    /// The task is unknown or deleted.
    case notFound
    /// The note is end-to-end encrypted: an append is content and would have to be
    /// encrypted, which this client does not do.
    case encrypted
    /// The user may only read this task (a viewer of a shared project).
    case notAllowed
}
