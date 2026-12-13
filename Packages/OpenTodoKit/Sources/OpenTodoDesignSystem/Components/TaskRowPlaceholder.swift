import Foundation
import OpenTodoModel

#if canImport(SwiftUI)
import SwiftUI

/// A stand-in for a ``TaskRow`` while a list loads for the first time (docs/design.md
/// "States every screen must handle": placeholder rows only on first load).
///
/// It is a real ``TaskRow`` with invented content, redacted: the circle, the title and
/// the metadata line have exactly the size and spacing of a loaded row, at every text
/// size, so nothing jumps when the tasks arrive. The rows vary in shape (title only,
/// with a date, with a project, a two-line title) like a real list.
///
/// Decorative: VoiceOver skips it, and it takes no taps. The list around the
/// placeholders says "Loading" once, for all of them.
public struct TaskRowPlaceholder: View {
    /// How many distinct row shapes there are; ``init(_:)`` cycles through them.
    public static let shapeCount = PlaceholderShape.allCases.count

    private let shape: PlaceholderShape

    @Environment(\.calendar) private var calendar

    /// - Parameter index: The row's position in the placeholder list; picks one of
    ///   ``shapeCount`` shapes, so neighbouring rows differ.
    public init(_ index: Int = 0) {
        shape = PlaceholderShape.at(index)
    }

    public var body: some View {
        // `now` and the due date come from the same instant and the row's calendar, so
        // the due text is always "Today" and the row keeps its size.
        let now = Date()
        TaskRow(
            task: shape.task(now: now, calendar: calendar),
            projectName: shape.projectName,
            now: now,
            onToggleCompletion: {}
        )
        .redacted(reason: .placeholder)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif

/// The invented content behind ``TaskRowPlaceholder``. Never shown as text: the row is
/// redacted, so only the length of each string matters. Pure, so it is tested on Linux.
enum PlaceholderShape: CaseIterable {
    case dated
    case titleOnly
    case project
    case long

    /// The shape of the row at `index`, cycling through all shapes.
    static func at(_ index: Int) -> PlaceholderShape {
        let shapes = allCases
        return shapes[((index % shapes.count) + shapes.count) % shapes.count]
    }

    var title: String {
        switch self {
        case .dated: "Placeholder task title"
        case .titleOnly: "Short placeholder"
        case .project: "Another placeholder task"
        case .long: "A longer placeholder task title that wraps onto a second line"
        }
    }

    var projectName: String? {
        switch self {
        case .project, .long: "Project"
        case .dated, .titleOnly: nil
        }
    }

    func task(now: Date, calendar: Calendar) -> TaskItem {
        let due: Due? =
            switch self {
            case .dated, .long: .allDay(CalendarDay(now, in: calendar))
            case .titleOnly, .project: nil
            }
        return TaskItem(
            id: TaskID(rawValue: "placeholder-\(self)"),
            title: title,
            due: due,
            createdAt: now
        )
    }
}
