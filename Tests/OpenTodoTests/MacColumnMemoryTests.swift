#if os(macOS)
import SwiftUI
import Testing
@testable import OpenTodo

/// A Mac window opens with the sidebar as the user left it (audit F-11), but a narrow window
/// that hid it on its own leaves the user's choice alone.
@Suite("The Mac sidebar's visibility is kept")
@MainActor
struct MacColumnMemoryTests {
    @Test("Hiding or showing the sidebar in a wide window is kept")
    func wideWindow() {
        #expect(MacShell.keptSidebarHidden(.detailOnly, isNarrow: false) == true)
        #expect(MacShell.keptSidebarHidden(.all, isNarrow: false) == false)
        #expect(MacShell.keptSidebarHidden(.doubleColumn, isNarrow: false) == false)
    }

    @Test("A narrow window's own hiding is not kept")
    func narrowWindow() {
        #expect(MacShell.keptSidebarHidden(.detailOnly, isNarrow: true) == nil)
        #expect(MacShell.keptSidebarHidden(.all, isNarrow: true) == nil)
    }
}
#endif
