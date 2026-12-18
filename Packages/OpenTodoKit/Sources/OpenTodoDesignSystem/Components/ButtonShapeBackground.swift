#if canImport(SwiftUI)
import SwiftUI

extension View {
    /// A grey shape behind a plain text or symbol button while Button Shapes is on
    /// (Settings › Accessibility › Display & Text Size; "Borders" from iOS 26.1), as the
    /// system draws behind its own borderless buttons. The `.plain` button style draws
    /// none, so a word like "Undo" or a "+" looked like text with the setting on (audit
    /// H-17). Nothing while the setting is off.
    ///
    /// Put it on the button, after the label's frame and content shape, so the shape
    /// covers the whole target.
    public func buttonShapeWhenShown(in shape: some Shape = .capsule) -> some View {
        modifier(ButtonShapeBackground(shape: shape))
    }
}

private struct ButtonShapeBackground<Outline: Shape>: ViewModifier {
    let shape: Outline

    @Environment(\.accessibilityShowBorders) private var showsShapes

    func body(content: Content) -> some View {
        content.background {
            if showsShapes {
                shape
                    .fill(.fill.tertiary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
#endif
