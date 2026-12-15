import Testing
@testable import OpenTodo

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
@Suite("Sidebar appearance")
struct SidebarStyleTests {
    @Test("Every icon has a bundled template for each style", arguments: SidebarStyle.allCases)
    func templates(_ style: SidebarStyle) throws {
        for icon in SidebarIcon.allCases {
            let name = icon.asset(style)
            #if os(iOS)
            let image = try #require(UIImage(named: name))
            #expect(image.renderingMode == .alwaysTemplate)
            #elseif os(macOS)
            let image = try #require(NSImage(named: name))
            #expect(image.isTemplate)
            #endif
            #expect(image.size.width == image.size.height && image.size.width > 0)
        }
    }

    @Test func onlyCompactReducesRowSpacing() {
        #expect(SidebarStyle.clear.rowPadding == SidebarStyle.color.rowPadding)
        #expect(SidebarStyle.compact.rowPadding < SidebarStyle.clear.rowPadding)
    }
}
