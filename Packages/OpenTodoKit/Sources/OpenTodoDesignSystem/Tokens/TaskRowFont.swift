#if canImport(SwiftUI)
import SwiftUI

extension EnvironmentValues {
    /// A multiplier on top of the system text style, scoped to task list rows.
    @Entry public var taskRowScale: CGFloat = 1
}

private struct TaskRowFont: ViewModifier {
    @Environment(\.taskRowScale) private var scale
    let font: Font

    func body(content: Content) -> some View {
        content.font(scale == 1 ? font : font.scaled(by: scale))
    }
}

extension View {
    func taskRowFont(_ font: Font) -> some View {
        modifier(TaskRowFont(font: font))
    }
}
#endif
