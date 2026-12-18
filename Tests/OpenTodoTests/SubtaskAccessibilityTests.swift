import Foundation
import OpenTodoModel
import SwiftUI
import Testing
@testable import OpenTodo

/// What VoiceOver reads for subtasks: the toggle of a list's outline says whether it is
/// open, and a subtask says its priority, which its circle shows only as a colour.
@Suite("Subtasks in VoiceOver")
@MainActor
struct SubtaskAccessibilityTests {
    @Test("The outline's toggle reads its progress in words and whether it is open")
    func disclosure() {
        func value(_ isExpanded: Bool, _ language: String) -> String {
            TaskOutlineRow<EmptyView>.disclosureValue(
                done: 1, total: 3, isExpanded: isExpanded, locale: Locale(identifier: language))
        }
        // In words: VoiceOver reads "1/3" as the fraction "one third" (audit H-11).
        #expect(value(true, "en") == "1 of 3 done, Expanded")
        #expect(value(false, "en") == "1 of 3 done, Collapsed")
        #expect(value(true, "de") == "1 von 3 erledigt, Ausgeklappt")
        #expect(value(false, "de") == "1 von 3 erledigt, Eingeklappt")
    }

    #if os(iOS)
    @Test("A subtask in the detail reads its priority, then its state")
    func subtaskValue() {
        func value(priority: Int, done: Bool, _ language: String) -> String {
            var subtask = TaskItem(id: "subtask", title: "Call", priority: priority, createdAt: .distantPast)
            if done { subtask.completedAt = .distantPast }
            return TaskDetailSubtasks.spokenValue(of: subtask, locale: Locale(identifier: language))
        }
        #expect(value(priority: 1, done: true, "en") == "Priority 1, Completed")
        #expect(value(priority: 2, done: false, "en").hasPrefix("Priority 2"))
        #expect(value(priority: 1, done: true, "de").hasPrefix("Priorität 1, "))
    }
    #endif
}
