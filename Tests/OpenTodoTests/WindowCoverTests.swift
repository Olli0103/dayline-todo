#if os(iOS)
import Testing
import UIKit
@testable import OpenTodo

/// ⌘⌫ deletes the open task only when nothing covers the window in use. With two windows side
/// by side that is the key window, not whichever scene comes first in the unordered set of
/// scenes (audit E-5).
@MainActor
struct WindowCoverTests {
    @Test("Only a sheet over the key window covers it")
    func keyWindowOnly() throws {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        let keyWindow = windows.first(where: \.isKeyWindow)
        let key = try #require(keyWindow)
        let scene = try #require(key.windowScene)
        // Another window of the app, in the foreground beside the key one, with a sheet.
        let other = UIWindow(windowScene: scene)
        other.rootViewController = UIViewController()
        other.isHidden = false
        defer { other.isHidden = true }
        other.rootViewController?.present(UIViewController(), animated: false)
        defer { other.rootViewController?.dismiss(animated: false) }
        #expect(other.rootViewController?.presentedViewController != nil)
        #expect(!other.isKeyWindow)

        #expect(!WindowCover.isPresented(in: [other, key]), "The sheet is over the other window")
        #expect(!WindowCover.isPresented(in: [other]), "No window has the keyboard")

        let root = try #require(key.rootViewController)
        try #require(root.presentedViewController == nil, "The test host shows nothing over its window")
        root.present(UIViewController(), animated: false)
        defer { root.dismiss(animated: false) }
        #expect(WindowCover.isPresented(in: [other, key]))
    }
}
#endif
