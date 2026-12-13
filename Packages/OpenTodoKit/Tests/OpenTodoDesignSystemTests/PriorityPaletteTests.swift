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
