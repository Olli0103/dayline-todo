#if canImport(SwiftUI)
import SwiftUI

/// The colour of status text that must stand out: overdue dates (``StatusRole/overdue``),
/// failed or refused changes (``StatusRole/attention``) and errors under a field
/// (``StatusRole/error``), with a contrast of at
/// least 4.5:1 in light and dark mode, with and without Increase Contrast.
///
/// Dark mode uses system red and orange, which already reach that and adapt to
/// Increase Contrast. Light mode uses the darker tints of ``StatusPalette``, chosen
/// per contrast setting. Colour only adds to text that says the same thing.
///
/// ```swift
/// Text("Overdue since yesterday").foregroundStyle(StatusTint(.overdue))
/// ```
public struct StatusTint: ShapeStyle {
    public var role: StatusRole

    public init(_ role: StatusRole) {
        self.role = role
    }

    public func resolve(in environment: EnvironmentValues) -> Color {
        guard environment.colorScheme == .light else {
            return role == .attention ? Color.orange : Color.red
        }
        let tint = StatusPalette.light(role, increasedContrast: environment.colorSchemeContrast == .increased)
        return Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue)
    }
}

/// The colour of a priority (``PriorityPresentation/Tint``): system red for priority 1;
/// for priority 2 #B34700 in light mode and system orange in dark mode
/// (``PriorityPalette``, owner decision of 2026-12-10).
public struct PriorityTint: ShapeStyle {
    public var tint: PriorityPresentation.Tint

    public init(_ tint: PriorityPresentation.Tint) {
        self.tint = tint
    }

    public func resolve(in environment: EnvironmentValues) -> Color {
        Self.color(tint, colorScheme: environment.colorScheme)
    }

    /// The colour in `colorScheme`, for a place that needs a `Color` (a chip's fill).
    public static func color(_ tint: PriorityPresentation.Tint, colorScheme: ColorScheme) -> Color {
        switch tint {
        case .red: return .red
        case .orange:
            guard colorScheme == .light else { return .orange }
            let light = PriorityPalette.orangeLight
            return Color(.sRGB, red: light.red, green: light.green, blue: light.blue)
        }
    }
}
#endif
