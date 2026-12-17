import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// A task's title wherever it is shown or read outside a text field: an end-to-end
/// encrypted one (`enc:v1:…`) is "Encrypted title", never the stored value (lead
/// decision of 2026-12-12).
@Suite("TaskTitlePresentation")
struct TaskTitlePresentationTests {
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")
    static let secret = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"

    @Test("A plain title is shown as stored", arguments: ["Buy milk", "", "  spaced  ", "Größe ändern"])
    func plain(title: String) {
        let presentation = TaskTitlePresentation(title: title, locale: Self.english)
        #expect(presentation.text == title)
        #expect(!presentation.isEncrypted)
    }

    @Test(
        "An encrypted title is the placeholder, in English and German",
        arguments: [secret, "enc:v2:abc", "enc:v12:", "enc:v1:a:b:c"])
    func encrypted(title: String) {
        let english = TaskTitlePresentation(title: title, locale: Self.english)
        #expect(english.isEncrypted)
        #expect(english.text == "Encrypted title")
        let german = TaskTitlePresentation(title: title, locale: Self.german)
        #expect(german.isEncrypted)
        #expect(german.text == "Verschlüsselter Titel")
        #expect(TaskTitlePresentation.text(title, locale: Self.german) == "Verschlüsselter Titel")
    }

    @Test(
        "Text that only looks like the envelope stays a title",
        arguments: ["enc:", "enc:v:abc", "enc:vx:abc", "Enc:v1:abc", " enc:v1:abc", "About enc:v1:abc", "encv1:abc"])
    func lookalikes(title: String) {
        let presentation = TaskTitlePresentation(title: title, locale: Self.english)
        #expect(presentation.isEncrypted == EncryptedValue.isEncrypted(title))
        #expect(!presentation.isEncrypted)
        #expect(presentation.text == title)
    }

    @Test("Copied tasks are their titles, a line each; an encrypted one is the placeholder")
    func lines() {
        func task(_ title: String) -> TaskItem {
            TaskItem(id: .generate(), title: title, createdAt: Fixtures.referenceDate)
        }
        #expect(TaskTitlePresentation.lines([], locale: Self.english) == "")
        #expect(TaskTitlePresentation.lines([task("Buy milk")], locale: Self.english) == "Buy milk")
        #expect(
            TaskTitlePresentation.lines([task("Buy milk"), task(Self.secret), task("Call")], locale: Self.german)
                == "Buy milk\nVerschlüsselter Titel\nCall")
    }

    @Test("A task and its title give the same answer")
    func task() {
        let task = TaskItem(id: "secret", title: Self.secret, createdAt: Fixtures.referenceDate)
        let presentation = TaskTitlePresentation(task, locale: Self.english)
        #expect(presentation == TaskTitlePresentation(title: Self.secret, locale: Self.english))
        #expect(presentation.isEncrypted == task.isTitleEncrypted)
    }

    @Test("A row reads an encrypted title as the placeholder, with the rest of the row")
    func rowAccessibilityLabel() {
        for (locale, placeholder) in [(Self.english, "Encrypted title"), (Self.german, "Verschlüsselter Titel")] {
            let task = TaskItem(
                id: "secret", title: Self.secret, notes: "Bring the keys", priority: 4,
                createdAt: Fixtures.referenceDate)
            let row = TaskRowPresentation(
                task: task, projectName: "Home", now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar,
                locale: locale)
            #expect(row.accessibilityLabel.hasPrefix(placeholder))
            #expect(row.accessibilityLabel.contains("Bring the keys"))
            #expect(!row.accessibilityLabel.contains("enc:"))
            #expect(!row.accessibilityLabel.contains("Y2lwaGVydGV4dA"))
        }
    }

    @Test("A note that repeats the placeholder's words is still read: only a real title hides it")
    func placeholderIsNotATitle() {
        let plain = TaskItem(id: "plain", title: "Buy milk", notes: "Buy milk", createdAt: Fixtures.referenceDate)
        let row = TaskRowPresentation(
            task: plain, projectName: nil, now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar,
            locale: Self.english)
        #expect(row.accessibilityLabel == "Buy milk")
    }

    @Test("What is said after completing, reopening or restoring names the placeholder")
    func announcements() {
        let title = Self.secret
        let texts = [
            TaskActionFeedback.completion(title: title, isCompleted: true, locale: Self.english),
            TaskActionFeedback.completion(title: title, isCompleted: false, locale: Self.english),
            TaskActionFeedback.restored(title: title, locale: Self.english),
            TaskActionFeedback.completion(title: title, isCompleted: true, locale: Self.german),
            TaskActionFeedback.restored(title: title, locale: Self.german),
        ]
        for text in texts {
            #expect(!text.contains("enc:"))
            #expect(text.contains("Encrypted title") || text.contains("Verschlüsselter Titel"))
        }
        #expect(
            TaskActionFeedback.completion(title: "Buy milk", isCompleted: true, locale: Self.english)
                .contains("Buy milk"))
        let watch = TaskActionFeedback.watchCompletion(
            title: title, isCompleted: true, isPersisted: true, locale: Self.english)
        #expect(!"\(watch)".contains("enc:"))
    }
}
