#if canImport(SwiftUI)
import SwiftUI

extension EnvironmentValues {
    /// Whether the task row around a view is its list's selection, in an active or an
    /// inactive list. ``TaskRow`` sets it from its `isSelected` argument (the Mac);
    /// ``RowTint`` reads it.
    @Entry var isTaskRowSelected = false
}

/// A colour in a task row that gives way to the selected-row foreground on a selection
/// fill (issue #91, finding F3: red overdue text on the accent-coloured selection was
/// unreadable).
///
/// Apple's guidance for custom colours in a selected `List` row is to read
/// `EnvironmentValues.backgroundProminence` inside a custom `ShapeStyle` and fall back
/// to a system style when it is `.increased`: "Foreground elements above an increased
/// prominence background are typically adjusted to have higher contrast against a
/// potentially vivid color … System styles like `primary`, `secondary`, etc will
/// automatically resolve to an appropriate style in this context" (SwiftUI
/// documentation, `backgroundProminence`). So every colour of the row that is not a
/// system style (overdue red, the deadline's orange, priority red and orange, the sync
/// problem orange, the accent of a done circle) is a `RowTint`, which becomes
/// `.primary` (white on the accent fill) on a selected row. Secondary text does the
/// same (``SecondaryText``).
///
/// A selected row of an inactive list has a grey fill and keeps standard prominence;
/// red on that grey is below 4.5:1, so the tint also gives way when the row says it is
/// selected (``EnvironmentValues/isTaskRowSelected``). Everywhere else (every iPhone
/// list) it is the plain colour. The words always say the same thing ("Overdue",
/// "Deadline passed", "Not synced"); the colour only adds to them.
struct RowTint: ShapeStyle {
    enum Role: Hashable, Sendable {
        /// Overdue dates and passed deadlines: ``StatusTint`` (overdue).
        case overdue
        /// A deadline today or tomorrow: the orange family of ``StatusTint`` (attention),
        /// which keeps 4.5:1 where system orange does not.
        case deadlineSoon
        /// A failed or refused change: ``StatusTint`` (attention).
        case attention
        /// The circle of priority 1 (red) or 2 (orange).
        case priority(PriorityPresentation.Tint)
        /// The circle of a done task: the accent colour.
        case accent
    }

    var role: Role

    init(_ role: Role) {
        self.role = role
    }

    func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        if environment.isTaskRowSelected || environment.backgroundProminence == .increased {
            return AnyShapeStyle(.primary)
        }
        switch role {
        case .overdue: return AnyShapeStyle(StatusTint(.overdue))
        case .deadlineSoon, .attention: return AnyShapeStyle(StatusTint(.attention))
        case let .priority(tint): return AnyShapeStyle(PriorityTint(tint))
        case .accent: return AnyShapeStyle(.accentText)
        }
    }
}
#endif
