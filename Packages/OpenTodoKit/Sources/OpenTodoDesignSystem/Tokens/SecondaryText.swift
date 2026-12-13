import Foundation

#if canImport(SwiftUI)
import SwiftUI
#endif

/// The colour of secondary text that carries information: a row's project, labels and
/// metadata (docs/ux-concept.md §4.3, lead decision of 2026-12-07). Pure, so its
/// contrast is tested on Linux.
///
/// The system's `.secondary` falls below 4.5:1 on some backgrounds (the secondary
/// label colour is about 3.4:1 on white, see ``SyncStatusBadge``), so information text
/// uses this darker (light mode) or lighter (dark mode) grey instead. Enabled prompts use
/// the absolute primary foreground.
///
/// Every variant keeps at least 4.5:1 on every background in ``lightBackgrounds`` or
/// ``darkBackgrounds``; the Increase Contrast variants keep at least 6.5:1. The tests
/// check both. The SwiftUI style is ``SecondaryText``.
public enum SecondaryTextPalette {
    /// The grey for `colorScheme` light (`isDark == false`) or dark, with or without
    /// Increase Contrast.
    public static func color(isDark: Bool, increasedContrast: Bool) -> SRGBColor {
        switch (isDark, increasedContrast) {
        // 6.45:1 on white, 4.71:1 on the Mac's inactive selection (#DCDCDC).
        case (false, false): SRGBColor(hex: 0x5E5E62)
        // 11.35:1 on white, 8.28:1 on #DCDCDC.
        case (false, true): SRGBColor(hex: 0x3A3A3C)
        // 10.63:1 on black, 4.78:1 on the Mac's dark inactive selection (#464646).
        case (true, false): SRGBColor(hex: 0xB8B8BD)
        // 15.08:1 on black, 6.78:1 on #464646.
        case (true, true): SRGBColor(hex: 0xDADADF)
        }
    }

    /// The light backgrounds information text sits on.
    ///
    /// The Mac values are the commonly reported sRGB renderings of the AppKit colours,
    /// which Apple does not publish; check them with Digital Color Meter on a Mac when
    /// in doubt.
    public static let lightBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0xFFFFFF),  // iOS systemBackground; Mac list and text background
        SRGBColor(hex: 0xF2F2F7),  // iOS systemGroupedBackground
        SRGBColor(hex: 0xECECEC),  // Mac windowBackgroundColor
        SRGBColor(hex: 0xDCDCDC),  // Mac unemphasizedSelectedContentBackgroundColor
    ]

    /// The dark backgrounds information text sits on (Mac values: see
    /// ``lightBackgrounds``).
    public static let darkBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0x000000),  // iOS systemBackground
        SRGBColor(hex: 0x1C1C1E),  // iOS secondarySystemBackground, grouped rows
        SRGBColor(hex: 0x2C2C2E),  // iOS tertiarySystemBackground
        SRGBColor(hex: 0x1E1E1E),  // Mac controlBackgroundColor (lists)
        SRGBColor(hex: 0x323232),  // Mac windowBackgroundColor
        SRGBColor(hex: 0x464646),  // Mac unemphasizedSelectedContentBackgroundColor
    ]

    /// The lowest contrast every variant keeps on its backgrounds (WCAG 2 AA, body text).
    public static let minimumContrast = 4.5
    /// The lowest contrast the Increase Contrast variants keep.
    public static let minimumIncreasedContrast = 6.5
}

#if canImport(SwiftUI)
/// Secondary information text (project, labels, metadata) at 4.5:1 or more
/// (``SecondaryTextPalette``), in light and dark mode, with and without Increase
/// Contrast.
///
/// On a background of increased prominence (a selected, focused row of a `List` or
/// `Table`, filled with the accent colour), it resolves to the system's `.primary`
/// style, which the system turns into the high-contrast foreground for that fill. This
/// is the pattern Apple documents for custom styles in `EnvironmentValues.backgroundProminence`
/// ("prefer using this in a custom ShapeStyle"): a fixed grey would be unreadable on
/// the accent colour (issue #91, finding F3).
///
/// ```swift
/// Text(projectName).foregroundStyle(.secondaryText)
/// ```
public struct SecondaryText: ShapeStyle {
    private let onTintedFill: Bool

    public init(onTintedFill: Bool = false) {
        self.onTintedFill = onTintedFill
    }

    public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        if environment.backgroundProminence == .increased {
            return AnyShapeStyle(.primary)
        }
        let color = SecondaryTextPalette.color(
            isDark: environment.colorScheme == .dark,
            increasedContrast: onTintedFill || environment.colorSchemeContrast == .increased)
        return AnyShapeStyle(Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
    }
}

extension ShapeStyle where Self == SecondaryText {
    /// Secondary information text at 4.5:1 or more (``SecondaryText``).
    public static var secondaryText: SecondaryText { SecondaryText() }

    /// Secondary text over composite choice-tile fills, including dimmed sheet surfaces.
    public static var secondaryTextOnFill: SecondaryText { SecondaryText(onTintedFill: true) }
}
#endif
