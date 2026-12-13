#if os(macOS)
import AppKit

/// The optional Quick Entry item in the menu bar (owner decision Q6: off by default).
///
/// Until the Settings window exists (WP-42, #87) the choice is the stored default
/// ``defaultsKey`` (absent = off), toggled by File › Show Quick Entry in Menu Bar and
/// by the item's own Hide from Menu Bar. The item follows the default while the app
/// runs. Its menu offers Quick Entry; choosing it doesn't activate OpenTodo, so the
/// app the user is in keeps the focus.
@MainActor
final class QuickEntryMenuBarItem: NSObject {
    /// `UserDefaults` key: `true` shows the item. Absent means off.
    nonisolated static let defaultsKey = "QuickEntryShowsMenuBarItem"

    /// Opens the panel; set by ``QuickEntryController``.
    var onOpen: (@MainActor () -> Void)?

    private var statusItem: NSStatusItem?
    private var observer: (any NSObjectProtocol)?

    /// Shows the item if the default says so, and follows later changes.
    func start() {
        update()
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    private var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.defaultsKey)
    }

    private func update() {
        if isEnabled, statusItem == nil {
            statusItem = makeStatusItem()
        } else if !isEnabled, let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let name = String(localized: "Dayline Quick Entry", table: "QuickEntry")
        item.button?.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: name)
        item.button?.toolTip = name
        item.button?.setAccessibilityIdentifier("quick-entry-menu-bar-item")

        let menu = NSMenu()
        let open = NSMenuItem(
            title: String(localized: "Quick Entry", table: "QuickEntry"),
            action: #selector(openQuickEntry),
            keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let hide = NSMenuItem(
            title: String(localized: "Hide from Menu Bar", table: "QuickEntry"),
            action: #selector(hideFromMenuBar),
            keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        item.menu = menu
        return item
    }

    @objc private func openQuickEntry() {
        onOpen?()
    }

    @objc private func hideFromMenuBar() {
        UserDefaults.standard.set(false, forKey: Self.defaultsKey)
    }
}
#endif
