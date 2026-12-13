import Foundation

/// What the iPhone's Settings › Apple Watch page shows (issue #149, docs/ux-concept.md §5):
/// the connection to the Watch, when Today was last sent, and whether Send Today Now can
/// run. The app fills it from `WCSession` and ``PhoneWatchAccountLink``; the rules are here
/// so they are tested on Linux.
public struct PhoneWatchStatus: Hashable, Sendable {
    /// The session finished activating (until then nothing else is known).
    public var isActivated: Bool
    /// A Watch is paired with this iPhone.
    public var isPaired: Bool
    /// OpenTodo is installed on the paired Watch.
    public var isWatchAppInstalled: Bool
    /// The Watch app can be reached right now.
    public var isReachable: Bool
    /// An account is open on the iPhone (the Watch gets its Today).
    public var isSignedIn: Bool
    /// When the open account's Today was last sent to the Watch.
    public var todaySentAt: Date?

    public init(
        isActivated: Bool = false, isPaired: Bool = false, isWatchAppInstalled: Bool = false,
        isReachable: Bool = false, isSignedIn: Bool = false, todaySentAt: Date? = nil
    ) {
        self.isActivated = isActivated
        self.isPaired = isPaired
        self.isWatchAppInstalled = isWatchAppInstalled
        self.isReachable = isReachable
        self.isSignedIn = isSignedIn
        self.todaySentAt = todaySentAt
    }

    /// The connection row.
    public enum Connection: Hashable, Sendable {
        /// The session is still activating.
        case connecting
        /// No Watch is paired (the page is hidden then).
        case notPaired
        /// A Watch is paired, OpenTodo is not installed on it.
        case appNotInstalled
        /// The Watch app can be reached now.
        case reachable
        /// Installed, but not reachable now (out of range, asleep): Today and changes go
        /// through once it is.
        case notReachable
    }

    public var connection: Connection {
        guard isActivated else { return .connecting }
        guard isPaired else { return .notPaired }
        guard isWatchAppInstalled else { return .appNotInstalled }
        return isReachable ? .reachable : .notReachable
    }

    /// Whether Settings lists the Apple Watch page: only with a paired Watch (and never on
    /// the Mac, which has no Watch link).
    public var showsSettingsPage: Bool { isActivated && isPaired }

    /// Whether Send Today Now can run: an account is open and the Watch app installed.
    /// Reachability does not matter: application context waits for the Watch.
    public var canSendToday: Bool { isSignedIn && isActivated && isPaired && isWatchAppInstalled }
}
