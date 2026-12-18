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
        "With Increase Contrast the line around the opaque fill and around a chip reaches 3:1 on the fill and on every background around it",
        arguments: [false, true])
    func outlineContrast(isDark: Bool) throws {
        let outlines = [
            try #require(ControlSurfacePalette.outline(isDark: isDark, increasedContrast: true, treatment: .opaque)),
            try #require(ControlSurfacePalette.chipOutline(isDark: isDark, increasedContrast: true)),
        ]
        let backgrounds = ControlSurfacePalette.surroundings(isDark: isDark) + [ControlSurfacePalette.fill(isDark: isDark)]
        for outline in outlines {
            for background in backgrounds {
                let ratio = outline.contrastRatio(with: background)
                #expect(ratio >= ControlSurfacePalette.minimumOutlineContrast, "\(outline) on \(background): \(ratio)")
            }
        }
    }

    @Test(
        "Glass has no line of its own, also with Increase Contrast: the system's glass draws its border then (audit H-8)",
        arguments: [false, true], [false, true])
    func noOutlineOnGlass(isDark: Bool, increasedContrast: Bool) {
        #expect(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: increasedContrast, treatment: .glass)
                == nil)
    }

    @Test("The opaque fill has a hairline, a chip a line only with Increase Contrast", arguments: [false, true])
    func outlinePresence(isDark: Bool) throws {
        let hairline = try #require(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: false, treatment: .opaque))
        let strong = try #require(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: true, treatment: .opaque))
        let fill = ControlSurfacePalette.fill(isDark: isDark)
        // Increase Contrast is the stronger line, and the wider one.
        #expect(strong.contrastRatio(with: fill) > hairline.contrastRatio(with: fill))
        #expect(
            ControlSurfacePalette.outlineWidth(increasedContrast: true)
                > ControlSurfacePalette.outlineWidth(increasedContrast: false))
        #expect(ControlSurfacePalette.chipOutline(isDark: isDark, increasedContrast: false) == nil)
        #expect(ControlSurfacePalette.chipOutline(isDark: isDark, increasedContrast: true) == strong)
    }

    // MARK: Decoration (audit U1)

    @Test(
        "Decoration is never glass, with or without Reduce Transparency; a control keeps its glass",
        arguments: [false, true])
    func roleTreatment(reduceTransparency: Bool) {
        #expect(ControlSurfacePalette.treatment(for: .decoration, reduceTransparency: reduceTransparency) == .opaque)
        #expect(
            ControlSurfacePalette.treatment(for: .control, reduceTransparency: reduceTransparency)
                == ControlSurfacePalette.treatment(reduceTransparency: reduceTransparency))
        #expect(ControlSurfacePalette.treatment(for: .control, reduceTransparency: false) == .glass)
    }

    @Test(
        "Decoration keeps a line around its fill in every appearance, with Increase Contrast one of 3:1 on the fill and every background around it",
        arguments: [false, true], [false, true])
    func decorationOutline(isDark: Bool, reduceTransparency: Bool) throws {
        let treatment = ControlSurfacePalette.treatment(for: .decoration, reduceTransparency: reduceTransparency)
        let hairline = try #require(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: false, treatment: treatment))
        let boundary = try #require(
            ControlSurfacePalette.outline(isDark: isDark, increasedContrast: true, treatment: treatment))
        let fill = ControlSurfacePalette.fill(isDark: isDark)
        #expect(boundary.contrastRatio(with: fill) > hairline.contrastRatio(with: fill))
        for background in ControlSurfacePalette.surroundings(isDark: isDark) + [fill] {
            let ratio = boundary.contrastRatio(with: background)
            #expect(ratio >= ControlSurfacePalette.minimumOutlineContrast, "\(boundary) on \(background): \(ratio)")
        }
    }

    @Test(
        "The accent symbol keeps 4.5:1 on the decoration's fill for every accent, the Mac's text accent included",
        arguments: AccentAppearance.allCases)
    func accentOnDecoration(appearance: AccentAppearance) {
        let fill = ControlSurfacePalette.fill(isDark: appearance.isDark)
        for accent in AccentColorChoice.allCases {
            for color in [accent.color(appearance), accent.macTextColor(appearance)] {
                let ratio = color.contrastRatio(with: fill)
                #expect(ratio >= AccentPalette.minimumTextContrast, "\(accent) \(color) on \(fill): \(ratio)")
            }
        }
    }
}
