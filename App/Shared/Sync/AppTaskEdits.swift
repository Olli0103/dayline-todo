import OpenTodoFeatures
import SwiftUI

#if os(macOS)
import AppKit
#endif

extension EnvironmentValues {
    /// Where the account of `repository` keeps unsaved title, notes, subtask and comment
    /// text, set at the app root with it. `nil` (previews, tests) keeps it in memory.
    @Entry var taskEditDrafts: TaskEditDraftStore?
}

/// Unsaved text in the task details when the app is about to end: it is written to the
/// account's file at once, then saved (``TaskEditDraftStore``). The account's other drafts
/// are ``AppQuickAddDraft``.
@MainActor
final class AppTaskEdits {
    static let shared = AppTaskEdits()

    /// The open account's drafts, asked for each time, so they are never another account's.
    private var drafts: @MainActor () -> TaskEditDraftStore? = { nil }

    private init() {}

    /// Once, from `AppAccounts.connect()`.
    func connect(_ drafts: @escaping @MainActor () -> TaskEditDraftStore?) {
        self.drafts = drafts
    }

    /// The app may be ended from here on without another call (the app switcher, another
    /// app in front of the Mac's window).
    func record() {
        drafts()?.recordAll()
    }

    #if os(iOS)
    /// The saves on the way to the background, in background time of their own: iOS
    /// suspends the app within moments, and they also run while nothing may be sent.
    private lazy var saving = BackgroundFlush(
        system: AppBackgroundSync.backgroundTime(named: "Save edits"),
        mayRun: { true },
        prepare: { [weak self] in await self?.drafts()?.saveAll(addsSubtasks: false) },
        hasPendingChanges: { false }, flush: {}, cancel: {})

    func enteredBackground() {
        record()
        saving.start()
    }

    /// Waits for the saves, so the sync run that follows sends them too.
    func waitUntilSaved() async {
        await saving.waitUntilDone()
    }
    #endif

    #if os(macOS)
    private lazy var quit = MacQuit(
        reply: { NSApplication.shared.reply(toApplicationShouldTerminate: $0) }, quitsAnyway: Self.quitsAnyway)

    func shouldTerminate() -> NSApplication.TerminateReply {
        quit.shouldTerminate(saving: drafts())
    }

    /// Text could neither be saved nor kept on this Mac. Cancel is the default: it leaves
    /// the text where it can be copied.
    private static func quitsAnyway() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Some text couldn't be saved", table: "Mac")
        alert.informativeText = String(
            localized: "If you quit now, text you typed in a task's details is lost. Cancel to copy it first.",
            table: "Mac")
        alert.addButton(withTitle: String(localized: "Cancel", table: "Mac"))
        alert.addButton(withTitle: String(localized: "Quit Anyway", table: "Mac")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
    #endif
}

#if os(macOS)
/// Quit (⌘Q, the Dock, logging out) waits for the edits in the task details.
@MainActor
final class MacQuit {
    private let timeLimit: TimeInterval
    private let reply: @MainActor (Bool) -> Void
    private let quitsAnyway: @MainActor () -> Bool
    /// The drafts of the quit that waits for its saves.
    private var saving: TaskEditDraftStore?
    private var limit: Timer?

    /// - Parameters:
    ///   - timeLimit: How long Quit waits for the saves. The text is on disk by then.
    ///   - reply: Answers AppKit after `.terminateLater`.
    ///   - quitsAnyway: Asks the user when text would be lost.
    init(
        timeLimit: TimeInterval = 5, reply: @escaping @MainActor (Bool) -> Void,
        quitsAnyway: @escaping @MainActor () -> Bool
    ) {
        self.timeLimit = timeLimit
        self.reply = reply
        self.quitsAnyway = quitsAnyway
    }

    func shouldTerminate(saving drafts: TaskEditDraftStore?) -> NSApplication.TerminateReply {
        guard saving == nil else { return .terminateLater }
        guard let drafts, drafts.needsSaving else { return .terminateNow }
        saving = drafts
        drafts.recordAll()
        // A run loop timer, not a task: AppKit waits for the reply in a nested run loop,
        // and when Quit was asked for from the main queue no task runs until it ends.
        let limit = Timer(timeInterval: timeLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        RunLoop.main.add(limit, forMode: .common)
        self.limit = limit
        Task {
            await drafts.saveAll(addsSubtasks: true)
            finish()
        }
        return .terminateLater
    }

    private func finish() {
        guard let drafts = saving else { return }
        limit?.invalidate()
        limit = nil
        let isKept = drafts.recordAll()
        // Asked before `saving` is cleared: the alert runs the run loop, and a second Quit
        // must not start meanwhile.
        let quits = isKept || quitsAnyway()
        saving = nil
        reply(quits)
    }
}

/// Only what SwiftUI has no scene event for: the question before the app quits.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppTaskEdits.shared.shouldTerminate()
    }
}
#endif
