import Foundation
import Testing
import OpenTodoDesignSystem

/// Priority 2's circle colour (owner decision of 2026-12-10): #B34700 in light mode, system
/// orange in dark mode as long as it keeps 3:1, the contrast a graphical object needs.
@Suite("Priority palette")
struct PriorityPaletteTests {
    @Test("Light mode: #B34700 keeps 3:1 (in fact 4.5:1) on every light background")
    func light() {
        #expect(PriorityPalette.orangeLight.description == "#B34700")
        for background in StatusPalette.lightBackgrounds {
            #expect(PriorityPalette.orangeLight.contrastRatio(with: background) >= 4.5, "\(background)")
        }
    }

    @Test("System orange would not: 2.3:1 on white")
    func systemOrangeOnWhite() {
        let systemOrangeLight = SRGBColor(hex: 0xFF9500)
        #expect(systemOrangeLight.contrastRatio(with: SRGBColor(hex: 0xFFFFFF)) < 3)
    }

    @Test("Dark mode stays system orange: at least 3:1 on every dark background")
    func dark() {
        for background in PriorityPalette.darkBackgrounds {
            #expect(PriorityPalette.orangeDark.contrastRatio(with: background) >= 3, "\(background)")
        }
    }
}

/// Priority in words where only the circle's colour shows it.
@Suite("Priority cue")
struct PriorityCueTests {
    private func cue(_ priority: Int, _ language: String, differentiate: Bool = true) -> String? {
        PriorityPresentation(priority: priority, locale: Locale(identifier: language))?
            .cueText(differentiateWithoutColor: differentiate)
    }

    @Test("P1 and P2 get words with Differentiate Without Color", arguments: ["en", "de"])
    func tintedLevels(language: String) {
        #expect(cue(1, language) == "P1")
        #expect(cue(2, language) == "P2")
    }

    @Test("Levels without a colour, and everyone without the setting, get none")
    func noCue() {
        #expect(cue(3, "en") == nil)
        #expect(cue(4, "en") == nil)
        #expect(cue(1, "en", differentiate: false) == nil)
    }
}
