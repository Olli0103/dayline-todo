import Foundation
import Testing
@testable import OpenTodoDesignSystem

@Suite("Secondary text contrast")
struct SecondaryTextTests {
    @Test(
        "Every variant reaches 4.5:1 on its backgrounds; Increase Contrast reaches 6.5:1",
        arguments: [false, true], [false, true])
    func contrast(isDark: Bool, increasedContrast: Bool) {
        let color = SecondaryTextPalette.color(isDark: isDark, increasedContrast: increasedContrast)
        let backgrounds = isDark ? SecondaryTextPalette.darkBackgrounds : SecondaryTextPalette.lightBackgrounds
        let minimum = increasedContrast
            ? SecondaryTextPalette.minimumIncreasedContrast
            : SecondaryTextPalette.minimumContrast
        for background in backgrounds {
            let ratio = color.contrastRatio(with: background)
            #expect(ratio >= minimum, "\(color) on \(background): \(ratio)")
        }
    }

    @Test("Increase Contrast is stronger than standard on every background", arguments: [false, true])
    func increasedIsStronger(isDark: Bool) {
        let standard = SecondaryTextPalette.color(isDark: isDark, increasedContrast: false)
        let increased = SecondaryTextPalette.color(isDark: isDark, increasedContrast: true)
        let backgrounds = isDark ? SecondaryTextPalette.darkBackgrounds : SecondaryTextPalette.lightBackgrounds
        for background in backgrounds {
            #expect(increased.contrastRatio(with: background) > standard.contrastRatio(with: background))
        }
    }

    @Test("Stronger than the system's secondary label on white")
    func strongerThanSystemSecondary() {
        // iOS secondaryLabel (#3C3C43 at 60 %) composited on white: about #8A8A8E, 3.4:1.
        let white = SRGBColor(hex: 0xFFFFFF)
        let systemSecondary = SRGBColor(hex: 0x8A8A8E)
        #expect(systemSecondary.contrastRatio(with: white) < SecondaryTextPalette.minimumContrast)
        let token = SecondaryTextPalette.color(isDark: false, increasedContrast: false)
        #expect(token.contrastRatio(with: white) > systemSecondary.contrastRatio(with: white))
    }

    @Test("The backgrounds cover the iOS and Mac surfaces, light and dark")
    func backgrounds() {
        #expect(SecondaryTextPalette.lightBackgrounds.contains(SRGBColor(hex: 0xFFFFFF)))
        #expect(SecondaryTextPalette.darkBackgrounds.contains(SRGBColor(hex: 0x000000)))
        // Every light background is lighter than every dark one.
        let darkest = SecondaryTextPalette.lightBackgrounds.map(\.relativeLuminance).min() ?? 0
        let lightest = SecondaryTextPalette.darkBackgrounds.map(\.relativeLuminance).max() ?? 1
        #expect(darkest > lightest)
    }
}
