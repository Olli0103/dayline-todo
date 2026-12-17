#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoRepository
import SwiftUI

/// Quick Entry (WP-43, docs/ux-concept.md §3.3): Quick Add in a floating panel over
/// whatever app is in front, so a task can be captured from anywhere on the Mac.
///
/// - **Opens from** the keyboard shortcut recorded in Settings › Shortcuts (``shortcut``, a
///   global hot key, issue #309; ⌃⌥⌘Space unless the user changed it), the New Task App
///   Shortcut (`OpenQuickAddIntent`, which runs in the background on the Mac and is routed
///   here by ``QuickAddIntentBridge``), which the user can also bind to a key in the
///   Shortcuts app (docs/help/mac-quick-entry.md), from File › Quick Entry, and from the
///   optional menu bar item (``QuickEntryMenuBarItem``, off by default).
/// - **Signed out** (``QuickAddIntentBridge`` has no repository): the panel says "Sign in
///   to OpenTodo first" and offers Open OpenTodo (``QuickEntrySignInView``).
/// - **The form** is the app's ``QuickAddView`` on its own ``QuickAddModel``, on the
///   same repository as the windows (``QuickAddIntentBridge/repository``, the account's):
///   one `create` command, to the Inbox or the chosen project. No other data path.
///   Return saves and closes; Esc closes (asking first for an edited draft, like
///   Quick Add everywhere). The draft has its own file, so it survives the app being
///   terminated without touching the windows' Quick Add draft. Like that one, it belongs
///   to the account (``AppQuickAddDraft/quickEntryStore``, in the account's data folder):
///   sign-out deletes it, and another account never sees it (issue #123). When the app sets
///   another repository, the panel closes and its ``QuickEntrySession`` ends at once; the
///   next one starts on the new account. Typing writes
///   it at most twice a second (issue #253); the panel writes what is still only in
///   memory when it closes or stops being the key window, and the app when it resigns
///   active or terminates (``AppQuickAddDraft/flush()``). The panel takes typing while
///   OpenTodo itself stays inactive, so no change of the app's scene phase or
///   activation covers it; quitting does, however OpenTodo is quit (⌘Q, the Dock, logging
///   out), since the app writes the drafts before it terminates.
/// - **Services** › New Task in Dayline (audit F-20, ``MacServiceProvider``) opens the panel
///   with the selected text's first line added to the title and the whole text attached as
///   the task's notes (``QuickAddModel/attachedNotes``). Those notes are never written to
///   the draft's file. They go when the task is saved, when the panel closes or is
///   cancelled, and with the session when the account changes.
/// - **Undo** (issue #106): every saved task is handed to a window (``undoHandoff``);
///   the active window registers it like its own Quick Add's, so Edit › Undo Add Task
///   (⌘Z) there removes it and Redo brings it back, until the account changes.
/// - **The panel** is an `NSPanel` with the `.nonactivatingPanel` style. AppKit:
///   "The window is a panel or a subclass of NSPanel that does not activate the owning
///   app" (`NSWindow.StyleMask.nonactivatingPanel`). It is made key without
///   activating OpenTodo, so typing goes to it while the app the user was in stays
///   active, and closing it leaves the keyboard focus there; the main window is not
///   brought forward. The panel is titled (title bar hidden), because AppKit only lets
///   titled windows become key by default (`NSWindow.canBecomeKey`: "true if the
///   window's style mask includes the titled flag"), and because a titled window with
///   OpenTodo as owner is what `screencapture -l <window id>` and UI tests find
///   (ux-concept §8, F5). Panels hide when their app deactivates unless told otherwise
///   (`NSWindow.hidesOnDeactivate`: "the default value for NSPanel is true"), so it is
///   switched off: the panel is shown while another app is active. Hiding the app (⌘H)
///   hides every window that can hide (`NSWindow.canHide`), and the shortcut would then
///   show nothing until OpenTodo is unhidden; the panel doesn't hide (audit F-7).
@MainActor
final class QuickEntryController {
    static let shared = QuickEntryController()

    /// What opened the panel.
    enum Source {
        /// File › Quick Entry, inside the app.
        case menu
        /// The New Task App Shortcut, usually from a key bound in Shortcuts.
        case shortcut
        /// The menu bar item.
        case menuBarItem
        /// New Task in the Dock menu (``MacDockMenu``).
        case dockMenu
        /// The global keyboard shortcut from Settings (issue #309), pressed in any app.
        case globalShortcut
        /// Services › New Task in Dayline, chosen in another app with text selected (audit
        /// F-20, ``MacServices``).
        case service
    }

    /// The panel's identifier, for UI tests and the accessibility tree.
    static let panelIdentifier = "quick-entry"

    /// Tasks saved from the panel, until a window takes them onto its undo stack
    /// (`quickAddHost(_:)`).
    let undoHandoff = QuickAddUndoHandoff()

    /// The global keyboard shortcut (issue #309); Settings › Shortcuts records it. Registered
    /// from launch, since the commands hold this controller.
    let shortcut: QuickEntryShortcutModel

    /// The open repository's Quick Entry, from the first time the panel shows its form until
    /// the app sets another repository.
    private(set) var session: QuickEntrySession?
    /// What takes the undo steps of ``undoHandoff``'s saves off the windows' stacks again.
    var undoScope: RepositoryUndoScope? { session?.undoScope }

    private(set) var panel: NSPanel?
    private var resignKeyObserver: (any NSObjectProtocol)?
    private let bridge: QuickAddIntentBridge
    private let draftStore: @MainActor () -> any QuickAddDraftStore
    private var openedFrom: Source?
    private var openedAt = Date.distantPast
    private let activation = ActivationTracker()
    private let menuBarItem = QuickEntryMenuBarItem()

    /// - Parameters:
    ///   - bridge: Says which repository is open, and when it changes.
    ///   - draftStore: The open account's Quick Entry draft, read when a session starts.
    ///   - shortcut: The global shortcut's model.
    init(
        bridge: QuickAddIntentBridge, draftStore: @escaping @MainActor () -> any QuickAddDraftStore,
        shortcut: QuickEntryShortcutModel
    ) {
        self.bridge = bridge
        self.draftStore = draftStore
        self.shortcut = shortcut
        bridge.onRepositoryChange = { [weak self] in self?.repositoryDidChange() }
    }

    private convenience init() {
        let registrar = CarbonShortcutRegistrar()
        self.init(
            bridge: .shared, draftStore: { AppQuickAddDraft.quickEntryStore },
            shortcut: QuickEntryShortcutModel(store: UserDefaultsQuickEntryShortcutStore(), registrar: registrar))
        activation.start()
        menuBarItem.onOpen = { [weak self] in self?.show(from: .menuBarItem) }
        menuBarItem.start()
        registrar.onPress = { [weak self] in self?.show(from: .globalShortcut) }
        shortcut.start()
    }

    /// Shows the panel with the title focused, or brings it back if it is already
    /// shown. `title` goes into the title, after anything already typed there, and `notes`
    /// are attached to the task, after any attached already (Services).
    func show(from source: Source, title: String? = nil, notes: QuickAddNotes? = nil) {
        Task { await present(from: source, title: title, notes: notes) }
    }

    /// The panel's title once `text` is added to `typed`: the draft is never replaced, the
    /// text follows it after a space.
    static func title(_ typed: String, adding text: String) -> String {
        let kept = typed.trimmingCharacters(in: .whitespaces)
        return kept.isEmpty ? text : kept + " " + text
    }

    // MARK: - Showing and closing

    /// ``show(from:title:notes:)``, until the panel is on screen. Signed out, `title` and
    /// `notes` are dropped with the form.
    func present(from source: Source, title: String? = nil, notes: QuickAddNotes? = nil) async {
        // Without a repository (signed out) the panel says so and offers to open the app,
        // rather than saving into a placeholder. A database that is still opening is not
        // "signed out": the panel waits for it.
        await bridge.waitForAccount?()
        let content: Content
        // Read after the suspension so an intervening account switch wins.
        if let repository = bridge.repository {
            let session = session ?? makeSession(on: repository)
            session.model.present(in: .inbox)
            if let title { session.model.title = Self.title(session.model.title, adding: title) }
            if let notes { session.model.attachNotes(notes) }
            content = .form
        } else {
            content = .signIn
        }

        let panel = panel ?? makePanel()
        self.panel = panel
        let wasVisible = panel.isVisible
        if !wasVisible {
            openedFrom = source
            openedAt = Date()
        }
        if !wasVisible || content != shownContent {
            // A fresh view each time, so the title gets the focus again.
            install(content, in: panel)
            if !wasVisible { place(panel) }
        }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Hides the panel. If OpenTodo became active just to show it (for example when
    /// the system launched the app for the App Shortcut), the app the user was in
    /// becomes active again.
    func close() {
        close(returningFocus: true)
    }

    private func close(returningFocus: Bool) {
        // Text Services sent goes with this task only: not into the next time the panel opens.
        session?.model.removeAttachedNotes()
        guard let panel, panel.isVisible else { return }
        session?.flushDraft()
        removeContent(from: panel)
        if returningFocus, openedFrom == .shortcut || openedFrom == .globalShortcut || openedFrom == .service,
            NSApp.isActive,
            let previous = activation.appActiveBeforeOpenTodo(activatedAround: openedAt)
        {
            NSApp.yieldActivation(to: previous)
            _ = previous.activate(from: NSRunningApplication.current, options: [])
        }
        openedFrom = nil
    }

    /// The app set another repository, or none: the panel closes and its session ends, so
    /// opening it again starts on the new account. Also while the panel is hidden with the
    /// app, since unhiding would bring the old form back. The focus stays where it is: the
    /// user is signing in or out in OpenTodo.
    private func repositoryDidChange() {
        let ended = session
        session = nil
        ended?.invalidate()
        if let panel { removeContent(from: panel) }
        openedFrom = nil
    }

    private func removeContent(from panel: NSPanel) {
        // "Discard this task?" is a sheet of the panel; left attached, it would come back
        // with the next content.
        if let sheet = panel.attachedSheet { panel.endSheet(sheet) }
        panel.orderOut(nil)
        panel.contentViewController = nil
        shownContent = nil
        installation += 1
    }

    /// "Open OpenTodo" in the signed-out message: closes the panel and brings the
    /// app forward with a window (a reopen, so a window opens if none is left), where
    /// the user can sign in.
    private func openApp() {
        close(returningFocus: false)
        Self.reopenApp()
    }

    /// Brings the app forward, with a window if none is left, as a click on its Dock icon
    /// does.
    static func reopenApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL, configuration: configuration, completionHandler: nil)
    }

    // MARK: - Panel

    /// What the panel shows.
    enum Content {
        /// The Quick Add form.
        case form
        /// "Sign in to OpenTodo first" with Open OpenTodo.
        case signIn
    }

    private(set) var shownContent: Content?
    /// Counts the contents, so a form that is gone can't close the panel of the next one: a
    /// form asks to close in a task of its own after its model was saved or discarded.
    private var installation = 0

    private func install(_ content: Content, in panel: NSPanel) {
        installation += 1
        let close: @MainActor () -> Void = { [weak self, installation] in
            guard let self, self.installation == installation else { return }
            self.close()
        }
        let hosting: NSViewController
        switch content {
        case .form:
            guard let session else { return }
            hosting = hostingController(
                // Outside the app's scenes nothing else sets it, and the When picker would
                // read the placeholder's week start and tasks instead of the account's.
                QuickEntryView(model: session.model, onClose: close)
                    .environment(\.repository, session.repository))
        case .signIn:
            let openApp: @MainActor () -> Void = { [weak self] in self?.openApp() }
            hosting = hostingController(QuickEntrySignInView(openApp: openApp, onClose: close))
        }
        panel.contentViewController = hosting
        panel.setContentSize(hosting.view.fittingSize)
        shownContent = content
    }

    /// The panel is its own window, outside the app's scenes, so it sets the accent the
    /// user chose itself (`View.appAccent()`), as the windows do; without it Quick Add's
    /// chips and buttons would take the system's accent (issue #296).
    private func hostingController(_ view: some View) -> NSViewController {
        let hosting = NSHostingController(rootView: view.appAccent())
        hosting.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
        return hosting
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: QuickEntryView.width, height: 160),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: true)
        panel.title = String(localized: "Quick Entry", table: "QuickEntry")
        panel.identifier = NSUserInterfaceItemIdentifier(Self.panelIdentifier)
        panel.setAccessibilityIdentifier(Self.panelIdentifier)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isRestorable = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .utilityWindow
        // Over the app in front, on every Space and over full-screen apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Clicking into another app leaves the panel on screen but no longer key: what was
        // typed goes to disk now, as when the app leaves the foreground (issue #253).
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.flushDraft() }
        }
        return panel
    }

    /// Centred, in the upper part of the screen the user is working on.
    private func place(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            panel.center()
            return
        }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(
            NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.maxY - visible.height * 0.22 - size.height))
    }

    // MARK: - Repository and session

    /// One session per repository: ``repositoryDidChange()`` ends it before another one can
    /// start.
    private func makeSession(on repository: any Repository) -> QuickEntrySession {
        let session = QuickEntrySession(repository: repository, draftStore: draftStore(), undoHandoff: undoHandoff)
        self.session = session
        return session
    }
}

/// Remembers which app was active before OpenTodo, so closing a panel the App
/// Shortcut opened can give the focus back to it.
@MainActor
private final class ActivationTracker {
    private var lastActive: NSRunningApplication?
    private var beforeOpenTodo: NSRunningApplication?
    private var openTodoActivatedAt = Date.distantPast
    private var observer: (any NSObjectProtocol)?

    func start() {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current {
            lastActive = front
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.activated(app) }
        }
    }

    private func activated(_ app: NSRunningApplication?) {
        guard let app else { return }
        if app == .current {
            beforeOpenTodo = lastActive
            openTodoActivatedAt = Date()
        } else {
            lastActive = app
        }
    }

    /// The app that was active before OpenTodo, if OpenTodo became active close to
    /// `date` (shortly before the panel opened, or while it was opening).
    func appActiveBeforeOpenTodo(activatedAround date: Date) -> NSRunningApplication? {
        let offset = openTodoActivatedAt.timeIntervalSince(date)
        guard offset > -5, offset < 2, let app = beforeOpenTodo, !app.isTerminated else { return nil }
        return app
    }
}
#endif
