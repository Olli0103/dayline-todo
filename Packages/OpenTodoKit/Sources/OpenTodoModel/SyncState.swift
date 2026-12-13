/// Whether a local change has reached the server. Client-side only.
///
/// The UI always shows these states with text, never by colour alone
/// (docs/design.md). On the Watch, a change moves through
/// `savedOnWatch` → `sentToPhone` → `synced`.
public enum SyncState: Hashable, Sendable, Codable {
    /// The server has confirmed the latest change (Watch: "Synced").
    case synced
    /// Changed on this device and queued; not yet confirmed by the server
    /// ("Not synced" while offline, with a pending-changes count).
    case notSynced
    /// Watch only: queued on the Watch, the iPhone has not confirmed receipt yet
    /// ("Saved on Watch").
    case savedOnWatch
    /// Watch only: the iPhone confirmed receipt, the server has not confirmed yet
    /// ("Sent to iPhone").
    case sentToPhone
    /// Sending failed. The change is kept locally and can be retried
    /// ("Not synced" with Retry).
    case failed(AppError)
    /// The server refused the operation for good (`rejected` in the sync response,
    /// with a reason code such as `forbidden` or `invalid`) and returned its own
    /// value, which replaces the local one. This is the only kind of conflict the
    /// server reports: concurrent edits of the same field resolve silently by
    /// last-writer-wins and are never reported (server-contract.md, "Conflict
    /// behaviour").
    case rejected(reason: String)

    /// `true` while the change is still waiting for the server.
    public var isPending: Bool {
        switch self {
        case .notSynced, .savedOnWatch, .sentToPhone: true
        case .synced, .failed, .rejected: false
        }
    }
}
