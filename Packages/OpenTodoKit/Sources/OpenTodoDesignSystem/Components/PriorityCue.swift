#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// "P1" or "P2" beside a completion circle that only its colour marks, with Differentiate
/// Without Color; nothing otherwise, and nothing once the task is done, when the circle has
/// no priority colour (``PriorityPresentation/cueText(differentiateWithoutColor:)``).
///
/// For the compact places that are not a ``TaskRow``, whose metadata line says the same: a
/// subtask checklist, the Today widget. Hidden from VoiceOver, so the row says
/// ``PriorityPresentation/accessibilityLabel`` itself.
public struct PriorityCue: View {
    private let priority: Int
    private let isCompleted: Bool

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public init(priority: Int, isCompleted: Bool = false) {
        self.priority = priority
        self.isCompleted = isCompleted
    }

    public var body: some View {
        if !isCompleted,
            let text = PriorityPresentation(priority: priority, locale: locale)?
                .cueText(differentiateWithoutColor: differentiateWithoutColor)
        {
            Label(text, systemImage: "flag")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondaryText)
                .fixedSize()
                .accessibilityHidden(true)
        }
    }
}
#endif
