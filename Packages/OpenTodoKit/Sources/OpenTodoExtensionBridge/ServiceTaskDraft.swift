import Foundation

/// What Services › New Task in Dayline makes of the text another Mac app sends (audit F-20),
/// as the Share extension's "Save as Task" on iPhone and iPad does: Quick Entry opens with
/// ``title``, and the task gets ``notes``.
///
/// - **Title:** the Share extension's title for the same text (``SharedTaskDraft``): the first
///   line that isn't blank, its runs of white space one space, shortened at a word with "…"
///   past ``SharedTaskDraft/maximumTitleLength``. It can be edited in Quick Entry.
/// - **Notes:** the whole text, the first line included, with every line as it was. Windows
///   (CR LF) and old Mac (CR) line ends become line breaks (LF), like every other note's;
///   white space around the whole text is dropped, as the Share extension drops it. At most
///   ``SharedTaskDraft/maximumNotesBytes``, cut at a whole character like the Share
///   extension's notes; ``notesWereShortened`` then says so, so Quick Entry can tell the user.
public struct ServiceTaskDraft: Hashable, Sendable {
    public var title: String
    public var notes: String
    /// The text was longer than a note can be, and the notes are its beginning.
    public var notesWereShortened: Bool

    /// The draft for `text`; `nil` when the text is blank.
    public init?(text: String) {
        guard let shared = SharedTaskDraft(items: SharedItems(texts: [text])) else { return nil }
        let lines =
            text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lines.isEmpty else { return nil }
        title = shared.title
        (notes, notesWereShortened) = SharedTaskDraft.limitedNotes(lines)
    }
}

extension SharedTaskDraft {
    /// `notes` cut to ``maximumNotesBytes``, as the Share extension cuts its notes: the
    /// longest beginning of whole characters that fits. `wasShortened` is `true` when
    /// something was cut off.
    public static func limitedNotes(_ notes: String) -> (notes: String, wasShortened: Bool) {
        let limited = prefix(notes, maximumUTF8Bytes: maximumNotesBytes)
        return (limited, limited.utf8.count < notes.utf8.count)
    }
}
