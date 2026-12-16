import Foundation
import Testing
@testable import OpenTodoDesignSystem

@Suite("Note drafts and other devices (issue #27)")
struct NoteDraftPresentationTests {
    static let english = Locale(identifier: "en_US")
    static let german = Locale(identifier: "de_DE")
    static let draft = "Water the tomato plants.\n\n- [ ] Buy a hose"
    static let stored = "Water the tomato plants every evening."

    @Test("The notice and the sheet name both versions and both choices, in English and German")
    func conflict() {
        let english = NoteDraftConflictPresentation(draft: Self.draft, storedNotes: Self.stored, locale: Self.english)
        #expect(english.noticeTitle == "This note changed while you were editing it.")
        #expect(english.noticeDetail == "Your draft is not saved. Choose which version to keep.")
        #expect(english.compareTitle == "Compare Versions…")
        #expect(english.title == "Note Changed")
        #expect(english.explanation.hasSuffix("Both versions are kept until you choose one."))
        #expect(english.draft.title == "Your Draft")
        #expect(english.draft.copyTitle == "Copy Draft")
        #expect(english.stored.title == "Saved Version")
        #expect(english.stored.copyTitle == "Copy Saved Version")
        #expect(english.keepDraftTitle == "Keep My Draft")
        #expect(english.keepDraftFooter == "Your draft replaces the saved version. Undo brings it back.")
        #expect(english.keepStoredTitle == "Keep Saved Version")
        #expect(english.keepStoredFooter == "Your draft is discarded. Copy it first if you still need it.")
        #expect(english.copiedText == "Copied")
        #expect(english.cancelTitle == "Cancel")

        let german = NoteDraftConflictPresentation(draft: Self.draft, storedNotes: Self.stored, locale: Self.german)
        #expect(german.noticeTitle == "Diese Notiz hat sich geändert, während du sie bearbeitet hast.")
        #expect(german.noticeDetail == "Dein Entwurf ist nicht gespeichert. Wähle, welche Version bleibt.")
        #expect(german.compareTitle == "Versionen vergleichen …")
        #expect(german.title == "Notiz geändert")
        #expect(german.explanation.hasSuffix("Beide Versionen bleiben erhalten, bis du eine wählst."))
        #expect(german.draft.title == "Dein Entwurf")
        #expect(german.draft.copyTitle == "Entwurf kopieren")
        #expect(german.stored.title == "Gespeicherte Version")
        #expect(german.stored.copyTitle == "Gespeicherte Version kopieren")
        #expect(german.keepDraftTitle == "Meinen Entwurf behalten")
        #expect(german.keepStoredTitle == "Gespeicherte Version behalten")
        #expect(german.copiedText == "Kopiert")
        #expect(german.cancelTitle == "Abbrechen")
    }

    @Test("Both versions are shown as typed; a version without text says so and has nothing to copy")
    func versions() {
        let both = NoteDraftConflictPresentation(draft: Self.draft, storedNotes: Self.stored, locale: Self.english)
        #expect(both.draft.text == Self.draft)
        #expect(!both.draft.isEmpty)
        #expect(both.stored.text == Self.stored)
        #expect(!both.stored.isEmpty)

        // The other device removed the note, or the user cleared the field.
        let removed = NoteDraftConflictPresentation(draft: " \n", storedNotes: "", locale: Self.english)
        #expect(removed.draft.text == "No notes")
        #expect(removed.draft.isEmpty)
        #expect(removed.stored.text == "No notes")
        #expect(removed.stored.isEmpty)
        let german = NoteDraftConflictPresentation(draft: Self.draft, storedNotes: "", locale: Self.german)
        #expect(german.stored.text == "Keine Notizen")
        #expect(german.draft.text == Self.draft)
    }

    @Test("The notice for a draft of a note that became read-only, in English and German")
    func unsaved() {
        let english = UnsavedNoteDraftPresentation(draft: Self.draft, locale: Self.english)
        #expect(english.title == "Your draft was not saved.")
        #expect(english.detail == "This note can no longer be edited here. Copy your draft to keep it.")
        #expect(english.draft == Self.draft)
        #expect(english.copyTitle == "Copy Draft")
        #expect(english.copiedText == "Copied")
        #expect(english.discardTitle == "Discard Draft")

        let german = UnsavedNoteDraftPresentation(draft: Self.draft, locale: Self.german)
        #expect(german.title == "Dein Entwurf wurde nicht gespeichert.")
        #expect(german.detail == "Diese Notiz lässt sich hier nicht mehr bearbeiten. Kopiere deinen Entwurf, um ihn zu behalten.")
        #expect(german.draft == Self.draft)
        #expect(german.copyTitle == "Entwurf kopieren")
        #expect(german.discardTitle == "Entwurf verwerfen")
    }
}
