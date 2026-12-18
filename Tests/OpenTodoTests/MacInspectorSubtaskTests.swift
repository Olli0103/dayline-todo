#if os(macOS)
import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodo

/// The inspector's subtasks (audit F-2): an end-to-end encrypted title is the placeholder,
/// never the stored `enc:v1:…`, and the priority, which the circle shows only as a colour, is
/// said in words. Invented data only.
@Suite("Subtasks in the Mac inspector")
@MainActor
struct MacInspectorSubtaskTests {
    private static let english = Locale(identifier: "en_GB")
    private static let german = Locale(identifier: "de_DE")

    private static func subtask(_ title: String, priority: Int = TaskItem.defaultPriority, done: Bool = false)
        -> TaskItem
    {
        var task = TaskItem(id: "subtask", title: title, priority: priority, createdAt: .distantPast)
        if done { task.completedAt = .distantPast }
        return task
    }

    @Test("An encrypted title is read as the placeholder, in English and German")
    func encryptedTitle() {
        let secret = Self.subtask("enc:v1:bm9uY2U:Y2lwaGVydGV4dA")
        #expect(MacTaskSubtasks.spokenLabel(of: secret, locale: Self.english) == "Encrypted title")
        #expect(MacTaskSubtasks.spokenLabel(of: secret, locale: Self.german) == "Verschlüsselter Titel")
        #expect(MacTaskSubtasks.spokenLabel(of: Self.subtask("Call the plumber"), locale: Self.english) == "Call the plumber")
    }

    @Test("The priority is said before the state")
    func priorityInWords() {
        #expect(MacTaskSubtasks.spokenValue(of: Self.subtask("Call", priority: 1, done: true), locale: Self.english)
            == "Priority 1, Completed")
        #expect(MacTaskSubtasks.spokenValue(of: Self.subtask("Call", priority: 2), locale: Self.english) == "Priority 2")
        #expect(MacTaskSubtasks.spokenValue(of: Self.subtask("Call", priority: 1), locale: Self.german) == "Priorität 1")
        #expect(MacTaskSubtasks.spokenValue(of: Self.subtask("Call"), locale: Self.english).isEmpty)
    }
}
#endif
