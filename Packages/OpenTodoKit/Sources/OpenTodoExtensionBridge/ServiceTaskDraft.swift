import Foundation

/// What Services › New Task in Dayline makes of the text another Mac app sends (audit F-20):
/// what the Share extension's "Save as Task" on iPhone and iPad makes of the same text
/// (``SharedTaskDraft``). Quick Entry opens with ``title``, and the task gets ``notes``.
///
/// - **Title:** the first line that isn't blank, its runs of white space one space, shortened
///   at a word with "…" past ``SharedTaskDraft/maximumTitleLength``. It can be edited in
///   Quick Entry.
/// - **Notes:** the rest of the text, with every line as it was; the whole text when the title
///   had to be shortened; none when the text is that one line. Windows (CR LF) and old Mac (CR)
///   line ends become line breaks (LF) first, like every other note's. At most
///   ``SharedTaskDraft/maximumNotesBytes``, cut at a whole character like the Share
///   extension's notes; ``notesWereShortened`` then says so, so Quick Entry can tell the user.
public struct ServiceTaskDraft: Hashable, Sendable {
    public var title: String
    public var notes: String?
    /// The text was longer than a note can be, and ``notes`` are its beginning.
    public var notesWereShortened: Bool

    /// The draft for `text`; `nil` when the text is blank.
    public init?(text: String) {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard let (title, body) = SharedTaskDraft.titleAndBody(of: SharedItems(texts: [text])) else { return nil }
        self.title = title
        if body.isEmpty {
            (notes, notesWereShortened) = (nil, false)
        } else {
            (notes, notesWereShortened) = SharedTaskDraft.limitedNotes(body)
        }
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
