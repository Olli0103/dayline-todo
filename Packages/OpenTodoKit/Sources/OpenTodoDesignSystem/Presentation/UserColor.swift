import Foundation

/// A colour the user chose on the server (a project's or a label's `color`), read from
/// the raw string the server sends. Pure, so it is tested on Linux.
///
/// The server's format for project and label colours is **unknown** (the pinned schema
/// types both as a plain string; sections document a palette colour as `#rrggbb`;
/// question for the upstream maintainer). Handled here, and nothing else:
/// - `#rrggbb` and the short form `#rgb`, in either letter case, with surrounding
///   whitespace ignored, become that sRGB colour.
/// - Anything else (no `#`, a colour name, `#rrggbbaa`, an empty string) or no value at
///   all is `nil`, and the UI shows a neutral dot instead. A value is never guessed.
///
/// User colours only ever fill a small dot or symbol next to a name, never a background
/// or text (docs/ux-concept.md §4.3), and never carry meaning alone.
public enum UserColor {
    /// The stronger of black and white against this actual sRGB swatch.
    public static func selectionMark(on fill: SRGBColor) -> SRGBColor {
        AccentPalette.foreground(on: fill)
    }

    /// The sRGB colour in `value`, or `nil` when the format is not one of those above.
    public static func parse(_ value: String?) -> SRGBColor? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        var digits = String(trimmed.dropFirst())
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        if digits.count == 3 {
            digits = digits.map { "\($0)\($0)" }.joined()
        }
        guard digits.count == 6, let hex = UInt32(digits, radix: 16) else { return nil }
        return SRGBColor(hex: hex)
    }

    /// Below this contrast against the background a dot gets a hairline outline, so a
    /// very light or very dark colour still shows its shape (WCAG 2 non-text contrast).
    public static let minimumContrast = 3.0

    /// The backgrounds a dot sits on in dark mode: the plain list background and the
    /// inset-grouped row background.
    public static let darkBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0x000000),  // systemBackground
        SRGBColor(hex: 0x1C1C1E),  // secondarySystemGroupedBackground
    ]

    /// The backgrounds a dot sits on in light or dark mode.
    public static func backgrounds(dark: Bool) -> [SRGBColor] {
        dark ? darkBackgrounds : StatusPalette.lightBackgrounds
    }

    /// `true` when `color` reaches less than ``minimumContrast`` against one of the
    /// backgrounds of that appearance, so the dot needs a hairline outline.
    public static func needsOutline(_ color: SRGBColor, dark: Bool) -> Bool {
        backgrounds(dark: dark).contains { color.contrastRatio(with: $0) < minimumContrast }
    }
}
