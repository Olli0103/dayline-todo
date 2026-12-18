import Foundation
import Observation
import OpenTodoFeatures
import OpenTodoRepository
#if os(iOS)
import UIKit
#endif

/// Connects the capture App Intents to the running app: the repository they write to,
/// and requests to open Quick Add.
///
/// The repository follows the account (issue #123): the app sets it from `init()`, before
/// any window exists (the system can launch the app in the background for
/// `AddTaskIntent`), and again whenever the account's repository changes (sign-in,
/// sign-out, another account). While signed out there is none, and the intents fail with "You're not
/// signed in" (WP-50) instead of storing a task where it would be lost. On fixture data it is the
/// fixture repository the windows show. The rules are ``FollowedRepository``'s (tested in
/// OpenTodoFeatures).
@Observable
@MainActor
final class QuickAddIntentBridge {
    static let shared = QuickAddIntentBridge()

    @ObservationIgnored private var target = FollowedRepository()
    /// Increases with every request to open Quick Add; windows observe it.
    private(set) var openRequestCount = 0
    @ObservationIgnored private var hasPendingOpenRequest = false

    /// The repository capture intents write to; `nil` while signed out.
    var repository: (any Repository)? {
        target.repository
    }

    /// The repository with the owner whose data it holds (issue #60); `nil` while signed
    /// out. A task or project an intent hands to the system names that owner, and an intent
    /// acts on one only while its owner is this target's (``IntentRouting``).
    var intentTarget: IntentTarget? {
        target.target
    }

    /// Waits while the signed-in account's database is still being opened; set by the app on
    /// live data.
    @ObservationIgnored var waitForAccount: (@MainActor () async -> Void)?
    /// Whether an account is signed in whose data can't be reached right now
    /// (`AccountSession.isAccountDataPending`: its database is opening or failed to open, or
    /// the account list could not be read before the first unlock); set by the app on live
    /// data. An intent then says so instead of "not signed in" (``requiredTarget()``).
    @ObservationIgnored var isAccountDataPending: (@MainActor () -> Bool)?
    /// Whether the device is locked now (audit R4): Add Task then names no project, and the
    /// project picker offers none. On iPhone and iPad, while protected data is unavailable
    /// (a passcode is set and the device is locked); never on the Mac, where Siri needs the
    /// user to be signed in to the session.
    @ObservationIgnored var isDeviceLocked: @MainActor () -> Bool = QuickAddIntentBridge.isProtectedDataUnavailable

    /// The system's lock state, as ``isDeviceLocked`` reads it.
    static func isProtectedDataUnavailable() -> Bool {
        #if os(iOS)
        return !UIApplication.shared.isProtectedDataAvailable
        #else
        return false
        #endif
    }

    /// ``intentTarget`` once it is known whether there is one: the system starts the app for
    /// an intent, which then runs while the account's database is still opening. That is not
    /// "signed out".
    func readyTarget() async -> IntentTarget? {
        await waitForAccount?()
        return intentTarget
    }

    /// Makes `repository` the one intents use, replacing the previous one: the account's
    /// repository, or `nil` while signed out. `owner` is whose data it holds. Called by the
    /// app.
    func follow(_ repository: (any Repository)?, owner: RouteOwner = .fixtures) {
        target.follow(repository, owner: owner)
        onRepositoryChange?()
    }

    /// Called every time the app sets the repository (sign-in, sign-out, account switch),
    /// before ``follow(_:owner:)`` returns, so a holder of a model built on the old one ends
    /// it at once (the Mac's Quick Entry panel, `QuickEntryController`).
    @ObservationIgnored var onRepositoryChange: (@MainActor () -> Void)?

    /// A window's repository (`quickAddSheet(_:)`). Used only while the app has not set one
    /// with ``follow(_:)``, which is the case in previews.
    func register(_ repository: any Repository) {
        target.registerWindow(repository)
    }

    /// Asks a window to open Quick Add (`OpenQuickAddIntent`). On the Mac, the Quick
    /// Entry panel opens over the app in front instead, and no window is brought
    /// forward (WP-43, `QuickEntryController`).
    func requestQuickAdd() {
        #if os(macOS)
        QuickEntryController.shared.show(from: .shortcut)
        #else
        hasPendingOpenRequest = true
        openRequestCount += 1
        #endif
    }

    /// Takes the pending open request, if any. Only one window gets it.
    func consumeOpenRequest() -> Bool {
        defer { hasPendingOpenRequest = false }
        return hasPendingOpenRequest
    }
}
