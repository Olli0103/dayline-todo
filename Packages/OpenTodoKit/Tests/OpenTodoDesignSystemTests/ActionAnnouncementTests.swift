import Foundation
import OpenTodoDesignSystem
import Testing

@Suite("Action announcements")
struct ActionAnnouncementTests {
    @Test("Completion, reopening and local save in English and German")
    func completion() {
        let en = Locale(identifier: "en_US")
        let de = Locale(identifier: "de_DE")
        let title = "Save 20% (%@)"
        #expect(TaskActionFeedback.completion(title: title, isCompleted: true, locale: en) == "Completed: \(title)")
        #expect(TaskActionFeedback.completion(title: title, isCompleted: true, locale: de) == "Erledigt: \(title)")
        #expect(TaskActionFeedback.watchCompletion(title: title, isCompleted: true, isPersisted: true, locale: en)
            == .success("Completed: \(title). Saved on Watch."))
        #expect(TaskActionFeedback.watchCompletion(title: title, isCompleted: false, isPersisted: true, locale: de)
            == .success("Als nicht erledigt markiert: \(title). Auf der Watch gespeichert."))
        #expect(TaskActionFeedback.watchCompletion(title: title, isCompleted: false, isPersisted: false, locale: en)
            == .failure("The change couldn't be saved on Apple Watch."))
        #expect(TaskActionFeedback.watchCompletion(title: title, isCompleted: true, isPersisted: false, locale: de)
            == .failure("Die Änderung konnte auf der Apple Watch nicht gespeichert werden."))
    }

    /// A confirmation that waits behind other speech is often never heard: after a
    /// completion VoiceOver moves on to the next row and reads it (audit H-16). Success is
    /// spoken at once and may be cut short; a failure is never cut short.
    @Test("Success is spoken at the default priority, a failure at high priority")
    func priority() {
        #expect(ActionAnnouncement.success("Completed: Example").speechPriority == .default)
        #expect(ActionAnnouncement.failure("The change couldn't be saved.").speechPriority == .high)
    }

    @Test("Undo and redo confirm the reversal and give a group one spoken result")
    func reversal() {
        let en = Locale(identifier: "en_US")
        let de = Locale(identifier: "de_DE")
        #expect(TaskActionFeedback.restored(title: "Example", locale: en) == "Restored: Example")
        #expect(TaskActionFeedback.restored(count: 3, locale: de) == "3 Aufgaben wiederhergestellt")
        #expect(TaskActionFeedback.reversal("Changed title", isRedo: false, locale: en) == "Undid: Changed title")
        #expect(TaskActionFeedback.reversal("Titel geändert", isRedo: true, locale: de) == "Wiederholt: Titel geändert")
    }
}
