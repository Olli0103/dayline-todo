import Foundation

#if canImport(SwiftUI)
import SwiftUI
#endif

/// Layout values on the design system's four-point grid, with a two-point detail gap.
public enum Spacing {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
}

/// Corners for content and floating panels. Capsules use the native capsule shape.
public enum Radius {
    public static let small: CGFloat = 6
    public static let medium: CGFloat = 14
    public static let large: CGFloat = 24
}

#if canImport(SwiftUI)
extension Color {
    /// An enabled field's cue uses the absolute foreground on sheet and form surfaces.
    public static var readablePrompt: Color { Color.primary }
}

/// Color.primary keeps its meaning inside list headers.
public enum DesignColor {
    public static var headingText: Color { Color.primary }
    public static var symbolNeutral: Color { Color.secondary }
}
#endif
