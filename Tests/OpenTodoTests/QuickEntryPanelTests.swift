#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// The Quick Entry panel after ⌘H and while the account's database is still opening.
/// Each test has its own controller and panel. Invented data only.
@MainActor
@Suite(.serialized)
struct QuickEntryPanelTests {
    private func makeController(_ bridge: QuickAddIntentBridge) -> QuickEntryController {
        QuickEntryController(
            bridge: bridge, draftStore: { InMemoryQuickAddDraftStore() },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()))
    }

    /// ⌘H hides the app with its windows; the panel still shows over the app in front when
    /// the shortcut is pressed afterwards (audit F-7).
    @Test func panelIsNotHiddenWithTheApp() async throws {
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [], tasks: []))
        let controller = makeController(bridge)
        defer {
            controller.close()
            bridge.follow(nil)
        }
        await controller.present(from: .menu)
        let panel = try #require(controller.panel)
        #expect(panel.isVisible)
        #expect(!panel.canHide)
    }

    /// The system can start the app for the shortcut while the account's database is still
    /// opening: the panel waits for it and shows the form, instead of asking to sign in
    /// when opening takes longer than a few tenths of a second (audit F-4/B-5).
    @Test func waitsForTheAccountInsteadOfAskingToSignIn() async throws {
        let bridge = QuickAddIntentBridge()
        let repository = FixtureRepository(projects: [], tasks: [])
        bridge.waitForAccount = { bridge.follow(repository) }
        let controller = makeController(bridge)
        defer {
            controller.close()
            bridge.follow(nil)
        }
        await controller.present(from: .menu)
        #expect(controller.shownContent == .form)
    }
}
#endif
