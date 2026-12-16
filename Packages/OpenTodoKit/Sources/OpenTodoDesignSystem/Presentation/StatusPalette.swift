import Foundation

/// The colour of status text that must stand out: overdue dates, sync problems and errors.
///
/// Status text is small (footnote, subheadline), so it needs a contrast of at least
/// 4.5:1 in every mode, with and without Increase Contrast (docs/design.md "Design
/// acceptance", issue #54). The system's red and orange reach that on dark
/// backgrounds but not on white: measured in the iOS 27 simulator, system red is
/// 3.57:1 and system orange 2.31:1 on white (4.56:1 and 4.55:1 with Increase
/// Contrast, below 4.5:1 on grouped backgrounds). So dark mode uses the system
/// colours and light mode a darker tint of the same hue (``StatusPalette``). The text
/// always says the same thing; the colour only adds to it.
public enum StatusRole: String, Hashable, Sendable, CaseIterable {
    /// An overdue due date: the red family.
    case overdue
    /// A change that failed or was refused: the orange family.
    case attention
    /// Input that can't be used, or a save that failed, said under the field it is about:
    /// the red family, as ``overdue``.
    case error
}

/// An sRGB colour with WCAG 2 contrast maths. Pure, so contrast is tested on Linux.
public struct SRGBColor: Hashable, Sendable, CustomStringConvertible {
    public var red: Double
    public var green: Double
    public var blue: Double

    /// `0xRRGGBB`.
    public init(hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    /// WCAG 2 relative luminance.
    public var relativeLuminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio, 1 to 21.
    public func contrastRatio(with other: SRGBColor) -> Double {
        let (a, b) = (relativeLuminance, other.relativeLuminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public var description: String {
        let value = [red, green, blue].reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
        return "#" + String(value, radix: 16, uppercase: true).leftPadded(to: 6)
    }
}

/// The light-mode status tints. Dark mode uses the system colours (see
/// ``StatusRole``).
///
/// Each tint keeps at least 4.5:1 against the light backgrounds a row or banner sits
/// on: white (plain lists, inset-grouped rows) and the grouped background `#F2F2F7`.
/// The tests check this for every role and contrast setting.
public enum StatusPalette {
    /// The tint for `role` in light mode.
    public static func light(_ role: StatusRole, increasedContrast: Bool) -> SRGBColor {
        switch (role, increasedContrast) {
        // Red family: 5.38:1 on white, 4.83:1 on #F2F2F7.
        case (.overdue, false), (.error, false): SRGBColor(hex: 0xD70015)
        // 7.36:1 on white, 6.60:1 on #F2F2F7.
        case (.overdue, true), (.error, true): SRGBColor(hex: 0xB0000D)
        // Orange family: 5.50:1 on white, 4.93:1 on #F2F2F7.
        case (.attention, false): SRGBColor(hex: 0xB34700)
        // 6.90:1 on white, 6.19:1 on #F2F2F7.
        case (.attention, true): SRGBColor(hex: 0x9A3D00)
        }
    }

    /// The light backgrounds status text is checked against.
    public static let lightBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0xFFFFFF),  // systemBackground, secondarySystemGroupedBackground
        SRGBColor(hex: 0xF2F2F7),  // systemGroupedBackground
    ]
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
