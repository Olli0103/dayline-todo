import Foundation
import OpenTodoExtensionBridge

/// Text for the notes of the task being captured, which Quick Add has no field for: on the
/// Mac, the text Services › New Task in Dayline sends after its first line (audit F-20,
/// ``ServiceTaskDraft``), line breaks included. Quick Add says that it is attached and offers to remove it
/// (``QuickAddModel/attachedNotes``).
public struct QuickAddNotes: Hashable, Sendable {
    /// At most ``SharedTaskDraft/maximumNotesBytes``, the server's note size.
    public let text: String
    /// The text was longer than a note can be, and ``text`` is its beginning.
    public let wasShortened: Bool

    /// `text`, cut to the server's note size at a whole character when it is longer
    /// (``SharedTaskDraft/limitedNotes(_:)``).
    /// - Parameter wasShortened: The text was already cut before it came here.
    public init(_ text: String, wasShortened: Bool = false) {
        let limited = SharedTaskDraft.limitedNotes(text)
        self.text = limited.notes
        self.wasShortened = wasShortened || limited.wasShortened
    }

    /// `true` when there is nothing but white space.
    var isBlank: Bool { text.allSatisfy(\.isWhitespace) }

    /// These notes, a blank line and `other`, cut to the server's note size.
    func appending(_ other: QuickAddNotes) -> QuickAddNotes {
        QuickAddNotes(text + "\n\n" + other.text, wasShortened: wasShortened || other.wasShortened)
    }
}
