#if os(macOS)
import AppKit
import OpenTodoFeatures

/// The app's `NSApplicationDelegate`, only for what SwiftUI's scenes don't offer.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    private let dockMenu = MacDockMenu(
        newTask: { QuickEntryController.shared.show(from: .dockMenu) },
        open: { request in
            AppIntentBridge.shared.request(request)
            QuickEntryController.reopenApp()
        })

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppTaskEdits.shared.shouldTerminate()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        dockMenu.makeMenu()
    }
}

/// What Dayline adds to its Dock icon's menu: New Task, which opens Quick Entry over the app
/// in front, and Today, Upcoming and Inbox, which show that list in a window (a new one if
/// none is left). The iPhone's and iPad's app icon offers the same places
/// (``HomeScreenQuickAction``).
@MainActor
final class MacDockMenu: NSObject {
    private let newTask: () -> Void
    private let open: (OpenRequest) -> Void

    init(newTask: @escaping () -> Void, open: @escaping (OpenRequest) -> Void) {
        self.newTask = newTask
        self.open = open
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item(String(localized: "New Task", table: "Mac"), #selector(addTask)))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Today", table: "Mac"), #selector(showToday)))
        menu.addItem(item(String(localized: "Upcoming", table: "Mac"), #selector(showUpcoming)))
        menu.addItem(item(String(localized: "Inbox", table: "Mac"), #selector(showInbox)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func addTask() { newTask() }
    @objc private func showToday() { open(.today) }
    @objc private func showUpcoming() { open(.upcoming) }
    @objc private func showInbox() { open(.inbox) }
}
#endif
