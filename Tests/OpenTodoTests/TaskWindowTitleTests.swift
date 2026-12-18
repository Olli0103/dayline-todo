#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import OpenTodo

/// A task's own window is named after its task in the window list and the app switcher, where
/// every task's window was "Task" (audit E-11).
@MainActor
struct TaskWindowTitleTests {
    @Test("The window has the task's title, never an encrypted one")
    func title() {
        let english = Locale(identifier: "en")
        #expect(SceneTitle.title(ofTask: "Pay the electricity bill", locale: english) == "Pay the electricity bill")
        #expect(SceneTitle.title(ofTask: "enc:v1:aW52ZW50ZWQ=", locale: english) == "Encrypted title")
        let untitled = SceneTitle.title(ofTask: nil)
        #expect(!untitled.isEmpty, "Until the task has loaded the window is a task's")
        #expect(SceneTitle.title(ofTask: "") == untitled)
    }

    @Test("The title goes to the window's scene")
    func sceneTitle() throws {
        let window = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first)
        let scene = try #require(window.windowScene)
        let previous = scene.title
        defer { scene.title = previous }
        let view = SceneTitle.SceneTitleView()
        view.title = "Pay the electricity bill"
        window.addSubview(view)
        defer { view.removeFromSuperview() }
        #expect(scene.title == "Pay the electricity bill")
        view.title = "Call the plumber"
        #expect(scene.title == "Call the plumber")
    }
}
#endif
