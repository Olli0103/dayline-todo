import Foundation
import OpenTodoModel
import OpenTodoRepository

/// What a list screen shows instead of, or around, its rows (docs/design.md, "States
/// every screen must handle").
public enum ListPhase: Hashable, Sendable {
    /// Nothing has arrived yet: placeholder rows. Only on first load; later updates
    /// never blank a list.
    case loading
    /// There is no local copy and the server can't be reached: say why and offer
    /// Retry or Sign in. Never a misleading empty list.
    case unavailable(AppError)
    /// There is no local copy and sync is paused until the user signs in again
    /// (`AppError.requiresSignIn`). The sign-in gate's banner says so and has the action,
    /// so this state only says that the tasks appear after signing in: one "Sign in
    /// again" per screen (issue #123).
    case waitingForSignIn
    /// Really empty: the list's empty state.
    case empty
    /// Rows to show.
    case content

    /// - Parameters:
    ///   - hasLoaded: Whether the list's first snapshot has arrived.
    ///   - isEmpty: Whether that snapshot has no rows.
    ///   - status: The repository's sync status, `nil` until it has arrived.
    public init(hasLoaded: Bool, isEmpty: Bool, status: RepositoryStatus?) {
        guard hasLoaded else {
            self = .loading
            return
        }
        guard isEmpty else {
            self = .content
            return
        }
        // An empty list only means "empty" once the local copy has been synced at
        // least once. Before that, it means "no data yet".
        guard let status else {
            self = .loading
            return
        }
        if status.lastSyncedAt != nil {
            self = .empty
        } else if let error = status.lastError, error.requiresSignIn {
            self = .waitingForSignIn
        } else if status.isOffline {
            self = .unavailable(status.lastError ?? .offline)
        } else if let error = status.lastError {
            self = .unavailable(error)
        } else {
            // Never synced, online, no error: the first sync is still running.
            self = .loading
        }
    }
}

/// The banner a list shows above its rows for the repository's sync status, or none
/// (`nil`). Text and actions are the view's job; this decides which case applies.
public enum StatusBanner: Hashable, Sendable {
    /// Changes failed to sync and stay "Not synced" until retried (design.md "Write
    /// failed"). Offers Retry.
    case notSynced(failedChanges: Int, error: AppError?)
    /// Offline with a local copy: content stays, with "Last synced" and the number of
    /// pending changes.
    case offline(lastSyncedAt: Date?, pendingChanges: Int)
    /// Like ``offline(lastSyncedAt:pendingChanges:)``, but the server (or the tunnel in
    /// front of it) is down, so the user doesn't check their own network.
    case serverUnreachable(lastSyncedAt: Date?, pendingChanges: Int)
    /// Sync does not work until somebody acts: the user signs in again, or the server's
    /// certificate is fixed or the server is updated.
    case needsAttention(AppError)

    /// An unsupported server pauses sync without failing the waiting changes.
    /// After an update the same Retry button asks for the server version again.
    public var offersRetry: Bool {
        switch self {
        case .notSynced, .needsAttention(.contract(_, .some)): true
        default: false
        }
    }

    /// The banner for `status`; `nil` when everything is fine or still unknown.
    /// Failed changes come first so the person sees how many need retrying.
    public init?(_ status: RepositoryStatus?) {
        guard let status else { return nil }
        if status.failedChangeCount > 0 {
            self = .notSynced(failedChanges: status.failedChangeCount, error: status.lastError)
        } else if status.isOffline {
            switch status.lastError {
            case .tunnelUnavailable, .timeout, .server:
                self = .serverUnreachable(
                    lastSyncedAt: status.lastSyncedAt, pendingChanges: status.pendingChangeCount)
            default:
                self = .offline(lastSyncedAt: status.lastSyncedAt, pendingChanges: status.pendingChangeCount)
            }
        } else if let error = status.lastError, !error.isTransient || error == .certificate {
            self = .needsAttention(error)
        } else {
            // Online, or a transient error that the next sync retries by itself.
            return nil
        }
    }
}
