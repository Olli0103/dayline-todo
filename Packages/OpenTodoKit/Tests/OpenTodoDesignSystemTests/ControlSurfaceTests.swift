import Foundation
import Testing
@testable import OpenTodoDesignSystem

@Suite("Control surface: Reduce Transparency and Increase Contrast")
struct ControlSurfaceTests {
    @Test("Glass unless Reduce Transparency is on")
    func treatment() {
        #expect(ControlSurfacePalette.treatment(reduceTransparency: false) == .glass)
        #expect(ControlSurfacePalette.treatment(reduceTransparency: true) == .opaque)
    }

    @Test("The opaque fill is a background the text tokens are checked on", arguments: [false, true])
    func fillIsACheckedBackground(isDark: Bool) {
        let fill = ControlSurfacePalette.fill(isDark: isDark)
        #expect(ControlSurfacePalette.surroundings(isDark: isDark).contains(fill))
        let accentBackgrounds = isDark ? AccentPalette.darkBackgrounds : AccentPalette.lightBackgrounds
        let (lightest, darkest) = (
            accentBackgrounds.map(\.relativeLuminance).max() ?? 0, accentBackgrounds.map(\.relativeLuminance).min() ?? 1
        )
        // Within the range accent text is checked on.
        #expect(fill.relativeLuminance <= lightest && fill.relativeLuminance >= darkest)
    }

    @Test(
        "Secondary and accent text keep 4.5:1 on the opaque fill", arguments: [false, true], [false, true])
    func textOnFill(isDark: Bool, increasedContrast: Bool) {
        let fill = ControlSurfacePalette.fill(isDark: isDark)
        let secondary = SecondaryTextPalette.color(isDark: isDark, increasedContrast: increasedContrast)
        #expect(secondary.contrastRatio(with: fill) >= SecondaryTextPalette.minimumContrast)
        for accent in AccentColorChoice.allCases {
            let color = accent.color(isDark: isDark, increasedContrast: increasedContrast)
            let ratio = color.contrastRatio(with: fill)
            #expect(ratio >= AccentPalette.minimumTextContrast, "\(accent) \(color) on \(fill): \(ratio)")
        }
    }

    @Test(
        "With Increase Contrast the outline reaches 3:1 on the fill and on every background around it",
        arguments: [false, true], [false, true])
    func outlineContrast(isDark: Bool, reduceTransparency: Bool) throws {
        let outline = try #require(
            ControlSurfacePalette.outline(
                isDark: isDark, increasedContrast: true, reduceTransparency: reduceTransparency))
        let backgrounds = ControlSurfacePalette.surroundings(isDark: isDark) + [ControlSurfacePalette.fill(isDark: isDark)]
        for background in backgrounds {
            let ratio = outline.contrastRatio(with: background)
            #expect(ratio >= ControlSurfacePalette.minimumOutlineContrast, "\(outline) on \(background): \(ratio)")
        }
    }

    @Test("Plain glass has no outline; the opaque fill has a hairline", arguments: [false, true])
    func outlinePresence(isDark: Bool) throws {
        #expect(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: false, reduceTransparency: false) == nil)
        let hairline = try #require(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: false, reduceTransparency: true))
        let strong = try #require(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: true, reduceTransparency: true))
        let fill = ControlSurfacePalette.fill(isDark: isDark)
        // Increase Contrast is the stronger line, and the wider one.
        #expect(strong.contrastRatio(with: fill) > hairline.contrastRatio(with: fill))
        #expect(
            ControlSurfacePalette.outlineWidth(increasedContrast: true)
                > ControlSurfacePalette.outlineWidth(increasedContrast: false))
    }
}
