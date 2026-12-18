import Foundation
import OpenTodoExtensionBridge

/// The New Task control's requests to open Quick Add, on the app's side (WP-51, audit R4;
/// `AppExtensionLink`).
///
/// A request arrives in the App Group folder (the control's intent ran in the widget
/// extension) or directly (``deliver(_:)``: it ran in the app's process,
/// ``SharedOpenRequestHandoff``). Quick Add opens for it exactly once, and only while it is
/// fresh (``SharedOpenRequest/isFresh(at:)``), once a scene is active:
/// - with the account's data open: at once;
/// - while the signed-in account's data is still being opened (a cold start, which the
///   control itself caused, or an account switch): the request waits for the data, in the
///   folder or here, instead of being taken and lost;
/// - while signed out: it is dropped, and the app shows the sign-in.
@MainActor
public final class QuickAddOpenRequests {
    /// What the app has open, as ``QuickAddOpenRequests`` needs to know it.
    public enum Account: Hashable, Sendable {
        /// No account is signed in.
        case signedOut
        /// An account is signed in, but its data is not open yet.
        case opening
        /// The account's data is open: Quick Add can save.
        case open
    }

    private let open: @MainActor () -> Void
    private let now: @MainActor () -> Date
    private var container: SharedContainer?
    private var isActive = false
    /// Unknown until the app says: a request waits rather than being dropped.
    private var account = Account.opening
    /// The request handed over in this process (``deliver(_:)``).
    private var delivered: SharedOpenRequest?

    /// - Parameters:
    ///   - open: opens Quick Add (`QuickAddIntentBridge.requestQuickAdd()`).
    ///   - now: the time a request's freshness is measured at.
    public init(open: @escaping @MainActor () -> Void, now: @escaping @MainActor () -> Date = { Date() }) {
        self.open = open
        self.now = now
    }

    /// The App Group folder the control's intent writes to; `nil` without one.
    public func use(_ container: SharedContainer?) {
        self.container = container
        check()
    }

    /// The app's account changed: a waiting request opens Quick Add once the data is open.
    public func accountChanged(_ account: Account) {
        self.account = account
        check()
    }

    /// The app became active or left the foreground.
    public func sceneChanged(isActive: Bool) {
        self.isActive = isActive
        check()
    }

    /// The control's intent ran in this process. A request it may have left in the folder
    /// before is taken with it, so Quick Add opens once.
    public func deliver(_ request: SharedOpenRequest) {
        _ = container?.takeOpenRequest(now: now())
        delivered = request
        check()
    }

    /// Opens Quick Add for a fresh request when it can, drops a request while signed out, and
    /// leaves it waiting otherwise. Also when the extensions tell the running app.
    public func check() {
        guard isActive else { return }
        switch account {
        case .opening:
            return
        case .signedOut:
            delivered = nil
            _ = container?.takeOpenRequest(now: now())
        case .open:
            let time = now()
            let fromFolder = container?.takeOpenRequest(now: time)
            let direct = delivered.flatMap { $0.isFresh(at: time) ? $0 : nil }
            delivered = nil
            guard fromFolder != nil || direct != nil else { return }
            open()
        }
    }
}
