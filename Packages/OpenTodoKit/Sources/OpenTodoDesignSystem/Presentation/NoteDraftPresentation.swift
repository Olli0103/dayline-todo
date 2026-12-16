import Foundation

/// The words for a note that changed while the user was editing it (issue #27), as when
/// another device saved a revision: the notice under the notes, and the sheet with both
/// versions and the choice between them. The iPhone task detail and the Mac inspector
/// show them. Both versions are shown as raw text, as the editor holds them, so nothing
/// of either is hidden by formatting. Pure, so it is tested on Linux in English and
/// German.
public struct NoteDraftConflictPresentation: Hashable, Sendable {
    /// One version: its heading and its text.
    public struct Version: Hashable, Sendable {
        /// "Your Draft" or "Saved Version".
        public var title: String
        /// The version's text as typed, or "No notes" for a blank one.
        public var text: String
        /// The version has no text: ``text`` is the placeholder, and there is nothing to copy.
        public var isEmpty: Bool
        /// "Copy Draft" or "Copy Saved Version".
        public var copyTitle: String
    }

    /// The notice: "This note changed while you were editing it."
    public var noticeTitle: String
    /// The notice: "Your draft is not saved. Choose which version to keep."
    public var noticeDetail: String
    /// The notice's action: "Compare Versions…".
    public var compareTitle: String
    /// The sheet's title: "Note Changed".
    public var title: String
    /// "The saved note is no longer the one your draft started from, …"
    public var explanation: String
    /// What the user typed and has not saved.
    public var draft: Version
    /// The note as it is stored now.
    public var stored: Version
    /// "Keep My Draft".
    public var keepDraftTitle: String
    /// What keeping the draft does: "Your draft replaces the saved version. …"
    public var keepDraftFooter: String
    /// "Keep Saved Version".
    public var keepStoredTitle: String
    /// What keeping the saved version does: "Your draft is discarded. …"
    public var keepStoredFooter: String
    /// Said in place of a Copy action right after it copied: "Copied".
    public var copiedText: String
    /// "Cancel": both versions stay until the user chooses.
    public var cancelTitle: String

    /// - Parameters:
    ///   - draft: The user's unsaved text (`NoteDraftConflict.draft`, OpenTodoFeatures).
    ///   - storedNotes: The note as stored now (`NoteDraftConflict.storedNotes`).
    ///   - locale: The language.
    public init(draft: String, storedNotes: String, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        let empty = text(.noteDraftEmpty)
        func version(_ title: DesignString, _ value: String, copy: DesignString) -> Version {
            let isEmpty = value.allSatisfy { $0.isWhitespace || $0.isNewline }
            return Version(title: text(title), text: isEmpty ? empty : value, isEmpty: isEmpty, copyTitle: text(copy))
        }
        noticeTitle = text(.noteDraftConflictNotice)
        noticeDetail = text(.noteDraftConflictNoticeDetail)
        compareTitle = text(.noteDraftCompare)
        title = text(.noteDraftConflictTitle)
        explanation = text(.noteDraftConflictExplanation)
        self.draft = version(.noteDraftYours, draft, copy: .noteDraftCopyDraft)
        stored = version(.noteDraftStored, storedNotes, copy: .noteDraftCopyStored)
        keepDraftTitle = text(.noteDraftKeepDraft)
        keepDraftFooter = text(.noteDraftKeepDraftFooter)
        keepStoredTitle = text(.noteDraftKeepStored)
        keepStoredFooter = text(.noteDraftKeepStoredFooter)
        copiedText = text(.noteDraftCopied)
        cancelTitle = text(.cancel)
    }
}

/// The words of the notice under a note that became read-only while the user was typing
/// (issue #27): the text could not be saved and can be copied or discarded. Pure, so it
/// is tested on Linux in English and German.
public struct UnsavedNoteDraftPresentation: Hashable, Sendable {
    /// "Your draft was not saved."
    public var title: String
    /// "This note can no longer be edited here. Copy your draft to keep it."
    public var detail: String
    /// The text the user typed, as typed.
    public var draft: String
    /// "Copy Draft".
    public var copyTitle: String
    /// Said in place of the Copy action right after it copied: "Copied".
    public var copiedText: String
    /// "Discard Draft".
    public var discardTitle: String

    /// - Parameters:
    ///   - draft: The unsaved text (`TaskDetailModel.unsavedNoteDraft`, OpenTodoFeatures).
    ///   - locale: The language.
    public init(draft: String, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        title = text(.noteDraftUnsavedTitle)
        detail = text(.noteDraftUnsavedDetail)
        self.draft = draft
        copyTitle = text(.noteDraftCopyDraft)
        copiedText = text(.noteDraftCopied)
        discardTitle = text(.noteDraftDiscard)
    }
}
