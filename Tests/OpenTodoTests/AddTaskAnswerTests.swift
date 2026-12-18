import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

/// Add Task's answer repeats the due it resolved also when the shortcut names a project
/// (December 2026 audit, D-4): "Added “Buy milk” to Errands for Friday, 18 December
/// 2026." The task always kept its due; the answer left it out, so a day or time that was
/// not meant went unheard.
@Suite("Add Task's answer")
@MainActor
struct AddTaskAnswerTests {
    private static let due = Due.floating(CalendarDay(year: 2026, month: 12, day: 18), hour: 9, minute: 0)

    private func answer(project: String?, due: Due?) throws -> String {
        var resource = AddTaskIntent.answer(title: "Buy milk", projectName: project, due: due)
        resource.locale = Locale(identifier: "en_GB")
        return String(localized: resource)
    }

    private var when: String {
        get throws { try #require(ShortcutDue.text(for: Self.due)) }
    }

    @Test func projectAndDue() throws {
        #expect(try answer(project: "Errands", due: Self.due) == "Added “Buy milk” to Errands for \(try when).")
    }

    @Test func projectAlone() throws {
        #expect(try answer(project: "Errands", due: nil) == "Added “Buy milk” to Errands.")
    }

    @Test func dueAlone() throws {
        #expect(try answer(project: nil, due: Self.due) == "Added “Buy milk” for \(try when).")
    }

    @Test func neither() throws {
        #expect(try answer(project: nil, due: nil) == "Added “Buy milk” to the Inbox.")
    }
}
