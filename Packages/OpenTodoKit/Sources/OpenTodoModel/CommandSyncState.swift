/// How far one performed ``Command`` got on its way to the server (issue #75).
///
/// ``SyncState`` describes a task (all its local changes together); this describes one
/// command, for callers that must not claim more than the server confirmed, such as
/// the Watch bridge, which shows "Synced" only on ``confirmed``.
///
/// A command becomes one or more ops (one per field, sometimes on several entities).
/// Its state combines theirs:
/// 1. ``rejected(reason:)`` when the server refused any of its ops for good. Final: the
///    command as a whole can never be confirmed, and retrying does not change that.
/// 2. Otherwise ``failed(_:)`` when any op is waiting after a failed send. It needs the
///    user's Retry; the latest failure in outbox order is reported.
/// 3. Otherwise ``sent`` when any op still waiting has been handed to the network.
/// 4. Otherwise ``pending`` while ops are waiting.
/// 5. ``confirmed`` once the server acknowledged every op, and ``cancelled`` when the
///    command was undone before any op was sent.
public enum CommandSyncState: Hashable, Sendable, Codable {
    /// The repository has no record of the command: it was never performed here, or it
    /// left the outbox without an outcome this device recorded (for example its task was
    /// purged on the server). Callers must not treat it as confirmed.
    case unknown
    /// Stored on this device and queued; nothing handed to the network yet.
    case pending
    /// At least one op was handed to the network and not every op is confirmed yet. The
    /// server may already hold part or all of it (a lost answer is resent and
    /// deduplicated by op ID).
    case sent
    /// The server acknowledged every op of the command. A command that changed nothing
    /// the server stores (no ops) is confirmed at once.
    case confirmed
    /// Sending failed; the ops are kept and go out again after Retry.
    case failed(AppError)
    /// The server refused an op of the command for good (its reason code, such as
    /// `forbidden` or `invalid`).
    case rejected(reason: String)
    /// Undone before any op was sent: the ops were dropped and never reach the server.
    case cancelled

    /// `true` for states that never change again: ``confirmed``, ``rejected(reason:)``
    /// and ``cancelled``.
    public var isFinal: Bool {
        switch self {
        case .confirmed, .rejected, .cancelled: true
        case .unknown, .pending, .sent, .failed: false
        }
    }
}
