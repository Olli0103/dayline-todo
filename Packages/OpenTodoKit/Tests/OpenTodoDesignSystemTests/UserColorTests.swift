import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

@Suite("User colours (project and label dots)")
struct UserColorTests {
    @Test("#rrggbb and #rgb become that colour, in either case, whitespace ignored")
    func parsesHex() {
        #expect(UserColor.parse("#e8590c") == SRGBColor(hex: 0xE8590C))
        #expect(UserColor.parse("#E8590C") == SRGBColor(hex: 0xE8590C))
        #expect(UserColor.parse("  #1c7ed6\n") == SRGBColor(hex: 0x1C7ED6))
        #expect(UserColor.parse("#abc") == SRGBColor(hex: 0xAABBCC))
        #expect(UserColor.parse("#FFF") == SRGBColor(hex: 0xFFFFFF))
    }

    @Test(
        "Any other value is unknown and shows the neutral dot",
        arguments: [
            nil, "", " ", "#", "e8590c", "red", "#12345", "#1234567", "#e8590c80", "#ggg", "#-12345", "#+12345",
        ] as [String?])
    func rejectsUnknownFormats(_ value: String?) {
        #expect(UserColor.parse(value) == nil)
    }

    @Test("Every sample project and label colour is read")
    func sampleColours() {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            for project in data.projects {
                #expect((UserColor.parse(project.color) == nil) == (project.color == nil), "\(project.name)")
            }
            for label in data.labels {
                #expect(UserColor.parse(label.color) != nil, "\(label.name)")
            }
        }
    }

    @Test("Very light dots get an outline in light mode, very dark ones in dark mode")
    func outline() throws {
        let white = try #require(UserColor.parse("#ffffff"))
        let black = try #require(UserColor.parse("#000000"))
        let yellow = try #require(UserColor.parse("#ffe066"))
        let blue = try #require(UserColor.parse("#1c7ed6"))
        #expect(UserColor.needsOutline(white, dark: false))
        #expect(!UserColor.needsOutline(white, dark: true))
        #expect(UserColor.needsOutline(black, dark: true))
        #expect(!UserColor.needsOutline(black, dark: false))
        #expect(UserColor.needsOutline(yellow, dark: false))
        // A saturated mid colour reads on both without an outline.
        #expect(!UserColor.needsOutline(blue, dark: false))
        #expect(!UserColor.needsOutline(blue, dark: true))
    }

    @Test("The outline rule is the 3:1 non-text contrast against each background")
    func outlineThreshold() {
        #expect(UserColor.minimumContrast == 3)
        for dark in [false, true] {
            for value in stride(from: 0, through: 0xFF, by: 0x11) {
                let grey = SRGBColor(hex: UInt32(value) * 0x010101)
                let lowest = UserColor.backgrounds(dark: dark).map { grey.contrastRatio(with: $0) }.min() ?? 0
                #expect(UserColor.needsOutline(grey, dark: dark) == (lowest < 3), "\(grey) dark: \(dark)")
            }
        }
    }

    @Test("Selection ticks are legible on every standard and custom swatch")
    func selectionMarkContrast() throws {
        for hex in StructurePalette.labelColors + ["#fff", "#000", "#777777", "#808080", "#C0DEC0"] {
            let fill = try #require(UserColor.parse(hex))
            let mark = UserColor.selectionMark(on: fill)
            #expect(mark.contrastRatio(with: fill) >= 4.5)
        }
    }

}
