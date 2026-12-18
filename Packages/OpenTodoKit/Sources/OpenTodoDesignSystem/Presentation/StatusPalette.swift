import Foundation

/// The colour of status text that must stand out: overdue dates, sync problems and errors.
///
/// Status text is small (footnote, subheadline), so it needs a contrast of at least
/// 4.5:1 in every mode, with and without Increase Contrast (docs/design.md "Design
/// acceptance", issue #54). The system's colours don't reach that everywhere: measured in
/// the iOS 27 simulator, system red is 3.57:1 and system orange 2.31:1 on white (4.56:1
/// and 4.55:1 with Increase Contrast, below 4.5:1 on grouped backgrounds), and in dark
/// mode system red (#FF4245) is 4.96:1 on #1C1C1E but only 4.06:1 on #2C2C2E, 3.31:1 on
/// #3A3A3C and 3.73:1 on the Mac's #323232 (audit H-1). So light mode uses darker tints
/// of the same hues, dark mode a lighter red and system orange (``StatusPalette``). The
/// text always says the same thing; the colour only adds to it.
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

/// The status tints (see ``StatusRole``).
///
/// Each tint keeps at least 4.5:1 against the backgrounds a row, banner or form sits on:
/// in light mode white (plain lists, inset-grouped rows) and the grouped background
/// `#F2F2F7` (``lightBackgrounds``); in dark mode black, the elevated backgrounds of
/// sheets and grouped forms up to `#3A3A3C`, and the Mac's window and form backgrounds
/// (``darkBackgrounds``). The tests check this for every role and contrast setting.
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

    /// The tint for `role` in dark mode, or `nil` for the system colour.
    ///
    /// The red family is lighter than system red, which falls below 4.5:1 on every dark
    /// background but `#1C1C1E` (audit H-1). The orange family keeps system orange, which
    /// reaches 4.5:1 on all of them and follows Increase Contrast by itself.
    public static func dark(_ role: StatusRole, increasedContrast: Bool) -> SRGBColor? {
        switch (role, increasedContrast) {
        // Red family: 4.68:1 on #3A3A3C, 5.28:1 on #323232, 5.74:1 on #2C2C2E.
        case (.overdue, false), (.error, false): SRGBColor(hex: 0xFF8080)
        // 5.55:1 on #3A3A3C, 6.27:1 on #323232, 6.81:1 on #2C2C2E.
        case (.overdue, true), (.error, true): SRGBColor(hex: 0xFF9999)
        case (.attention, _): nil
        }
    }

    /// The dark backgrounds status text is checked against.
    public static let darkBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0x000000),  // systemBackground
        SRGBColor(hex: 0x1C1C1E),  // secondarySystemBackground, elevated systemBackground
        SRGBColor(hex: 0x2C2C2E),  // elevated secondary background: sheets, grouped rows
        SRGBColor(hex: 0x3A3A3C),  // elevated tertiary background
        SRGBColor(hex: 0x1E1E1E),  // Mac window background
        SRGBColor(hex: 0x323232),  // Mac form and control background
    ]
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
