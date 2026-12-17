import OpenTodoDesignSystem
import SwiftUI

extension View {
    /// The Watch's look at the root of every screen (the app's window, and the snapshot tests):
    /// - **Accent** (audit H-10): Dayline's default accent (Iris), as the tint of every control
    ///   below and as the environment's ``AccentColorChoice`` for `.onAccent` labels on
    ///   prominent buttons. The Watch has no accent setting of its own; it follows the
    ///   iPhone's default, in its dark variant. Never `.accentColor` (the asset catalog's
    ///   system blue, issue #319).
    /// - **Always On** (audit G-5): while the display is dimmed (wrist down), views marked
    ///   `.privacySensitive()` (task titles) are redacted, so nothing private stays readable.
    ///   The system dims the screen by itself; the app adds no dimming of its own.
    func watchAppearance() -> some View {
        modifier(WatchAppearance())
    }
}

/// Implements `View.watchAppearance()`.
private struct WatchAppearance: ViewModifier {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    func body(content: Content) -> some View {
        content
            .redacted(reason: isLuminanceReduced ? .privacy : [])
            .tint(AccentColorChoice.default.dynamicColor)
            .environment(\.accentColorChoice, .default)
    }
}
