#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import OpenTodo

/// Show Welcome and Connect a Server in Settings bring a main window to the front
/// (``MacMainWindows``). A main window is known by the view inside it, never by the
/// identifier SwiftUI gives its windows, which is private and may change (audit F-16).
@MainActor
@Suite("Settings finds the main window without SwiftUI's window identifier", .serialized)
struct MacMainWindowsTests {
    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test("The main window on screen comes first; another window doesn't, whatever its identifier")
    func findsTheMainWindow() {
        let windows = MacMainWindows()
        let main = Self.makeWindow()
        let other = Self.makeWindow()
        // An identifier like the ones SwiftUI gives the windows of `WindowGroup(id: "main")`.
        other.identifier = NSUserInterfaceItemIdentifier("\(MacWindow.id)-AppWindow-1")
        windows.add(UUID()) { [weak main] in main }
        main.orderFrontRegardless()
        other.orderFrontRegardless()
        defer {
            main.close()
            other.close()
        }
        #expect(windows.front(of: [other, main]) === main)
    }

    @Test("Without a main window on screen there is none to bring to the front")
    func noMainWindowOnScreen() {
        let windows = MacMainWindows()
        let hidden = Self.makeWindow()
        let closed = Self.makeWindow()
        let closedID = UUID()
        windows.add(UUID()) { [weak hidden] in hidden }
        windows.add(closedID) { [weak closed] in closed }
        closed.orderFrontRegardless()
        windows.remove(closedID)
        defer { closed.close() }
        #expect(windows.front(of: [hidden, closed]) == nil, "One was never shown, the other left")
        #expect(MacMainWindows().front(of: [closed]) == nil)
    }

    @Test("Of two main windows on screen the one in front comes first")
    func frontOfTwo() {
        let windows = MacMainWindows()
        let back = Self.makeWindow()
        let front = Self.makeWindow()
        windows.add(UUID()) { [weak back] in back }
        windows.add(UUID()) { [weak front] in front }
        back.orderFrontRegardless()
        front.orderFrontRegardless()
        defer {
            back.close()
            front.close()
        }
        #expect(windows.front(of: [front, back]) === front)
    }
}
#endif
