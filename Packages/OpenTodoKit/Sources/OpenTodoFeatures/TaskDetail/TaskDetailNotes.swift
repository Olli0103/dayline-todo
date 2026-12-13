import Foundation
import OpenTodoModel

/// What the task detail shows in the place of the notes (issues #391 and #401), on
/// iPhone and Mac alike. Pure, so it is tested on Linux.
///
/// Owner decision of 2026-12-12: notes are formatted when reading and raw text, with
/// their Markdown marks, when typing; there is no live rich-text editor.
public enum TaskDetailNotesMode: Hashable, Sendable {
    /// The note is end-to-end encrypted: a placeholder, never the stored value.
    case encrypted
    /// The text field with the raw text: while the user edits, and for a task without
    /// notes, where it is the "Notes" prompt. `isEnabled` is `false` where the notes
    /// can't be changed (a viewer's task, a note that is a document).
    case editor(isEnabled: Bool)
    /// The notes formatted. `canEdit` says whether tapping them opens the editor; a
    /// note that is a document, and a task in a project the user may only view, stay
    /// formatted.
    case formatted(canEdit: Bool)

    /// - Parameters:
    ///   - task: The task as stored.
    ///   - draft: The notes as the detail holds them (``TaskDetailModel/notesDraft``).
    ///   - isEditing: The user opened the notes for editing and has not left them.
    ///   - isReadOnly: The task is in a project the user may only view.
    public init(task: TaskItem, draft: String, isEditing: Bool, isReadOnly: Bool) {
        if task.areNotesEncrypted {
            self = .encrypted
            return
        }
        let canEdit = task.canEditNotes && !isReadOnly
        if draft.allSatisfy({ $0.isWhitespace || $0.isNewline }) || (isEditing && canEdit) {
            self = .editor(isEnabled: canEdit)
        } else {
            self = .formatted(canEdit: canEdit)
        }
    }

    /// The formatted notes are shown, not the text field.
    public var isFormatted: Bool {
        if case .formatted = self { return true }
        return false
    }

    /// The notes can be typed in: the enabled field, or formatted notes that open it.
    public var canEdit: Bool {
        switch self {
        case .encrypted: false
        case .editor(let isEnabled): isEnabled
        case .formatted(let canEdit): canEdit
        }
    }
}

extension TaskItem {
    /// The title as the detail's title field holds it: empty for an end-to-end encrypted
    /// title, whose stored value is never put into a field (issue #401).
    public var editableTitle: String { isTitleEncrypted ? "" : title }

    /// The notes as the detail's notes field holds them: empty for no notes and for an
    /// end-to-end encrypted note, whose stored value is never put into a field.
    public var editableNotes: String { areNotesEncrypted ? "" : notes ?? "" }
}
