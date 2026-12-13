import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// The loading placeholders are real rows with invented content (docs/design.md
/// "States every screen must handle": placeholder rows on first load). Their size
/// only stays stable if the invented content always renders the same way.
@Suite("TaskRowPlaceholder")
struct TaskRowPlaceholderTests {
    @Test("Neighbouring rows differ, and the shapes cycle")
    func cycling() {
        let count = PlaceholderShape.allCases.count
        for index in 0..<(count * 2) {
            #expect(PlaceholderShape.at(index) != PlaceholderShape.at(index + 1))
            #expect(PlaceholderShape.at(index) == PlaceholderShape.at(index + count))
        }
        #expect(PlaceholderShape.at(-1) == PlaceholderShape.at(count - 1))
    }

    @Test("The rows have the shapes of real rows: title only, date, project, two lines")
    func anatomy() {
        let now = Fixtures.referenceDate
        let calendar = Fixtures.referenceCalendar
        let rows = PlaceholderShape.allCases.map { shape in
            TaskRowPresentation(
                task: shape.task(now: now, calendar: calendar), projectName: shape.projectName,
                now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        }
        #expect(rows.contains { !$0.hasMetadata })
        #expect(rows.contains { $0.due != nil && $0.projectName == nil })
        #expect(rows.contains { $0.due == nil && $0.projectName != nil })
        #expect(rows.contains { $0.due != nil && $0.projectName != nil })
    }

    @Test("A placeholder's date always reads as today, in any time zone")
    func dueIsToday() {
        let now = Fixtures.referenceDate
        for zone in ["Pacific/Kiritimati", "Europe/Berlin", "Pacific/Pago_Pago"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            for shape in PlaceholderShape.allCases {
                let row = TaskRowPresentation(
                    task: shape.task(now: now, calendar: calendar), projectName: shape.projectName,
                    now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
                if let due = row.due {
                    #expect(due.text == "Today", "\(shape) in \(zone)")
                    #expect(!due.isOverdue)
                }
            }
        }
    }
}
