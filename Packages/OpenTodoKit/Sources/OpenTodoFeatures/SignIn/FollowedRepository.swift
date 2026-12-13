import OpenTodoRepository

/// The repository that work outside the windows writes to (the capture App Intents): the
/// signed-in account's, as the app reports it on every change (issue #123), not the first
/// one any window registered.
///
/// - ``follow(_:)`` is the app's report from ``AccountSession/onRepositoryChange``: the
///   account's repository after sign-in or an account switch, `nil` while signed out. The
///   latest report always wins, `nil` included, so nothing is stored where it would be lost.
/// - ``registerWindow(_:)`` is a window's repository. It counts only while the app has not
///   reported one, which is the case in previews.
public struct FollowedRepository {
    private var reported: (any Repository)??
    private var window: (any Repository)?

    public init() {}

    /// The repository to write to; `nil` while signed out (or before anything is known).
    public var repository: (any Repository)? {
        switch reported {
        case let .some(repository): repository
        case .none: window
        }
    }

    /// Whether the app reported a repository (or the lack of one) at least once.
    public var isFollowingApp: Bool { reported != nil }

    /// Makes `repository` the one to write to, replacing the previous one; `nil` while
    /// signed out.
    public mutating func follow(_ repository: (any Repository)?) {
        reported = .some(repository)
    }

    /// A window's repository, used only while the app reported none. The first window's
    /// stays.
    public mutating func registerWindow(_ repository: any Repository) {
        if window == nil { window = repository }
    }
}
