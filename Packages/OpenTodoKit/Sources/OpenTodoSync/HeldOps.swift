import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Outbox ops a whole request failed for without a verdict of OpenTodo on any of them
/// (issues #31 and #14): a Cloudflare challenge, an HTML or proxy answer where JSON was
/// expected (`contract` from the transport), a server below the supported version, Access
/// or a rejected token. They are kept as failed, as before, and listed here (`sync_meta`,
/// `held_ops`) so that the engine can tell them from ops the server refused.
///
/// **How a failed request is classified** (``SyncEngine``):
///
/// | Failure of the request | Its ops | Sent again |
/// | --- | --- | --- |
/// | `offline`, `certificate`, `tunnelUnavailable`, `timeout`, `rateLimited`, `server` | stay pending | by the backoff and every trigger |
/// | `challenge`, `contract` from the transport, `accessDenied` | failed, **held** | after an exchange succeeded |
/// | `accessGate`, `accessExpired`, `unauthorized`, `expired`, `insufficientScope` | failed, **held** | after an exchange succeeded, so after the sign-in |
/// | 413 or `invalid_op` for one entity, any other refused request (403 `forbidden`, 400) | failed | only by Retry |
/// | an op that cannot be sent, `unknown_field` | failed | only by Retry |
/// | a final `rejected` reason | rejected | never |
///
/// **Order.** While an entity has a held op, none of its later ops is planned
/// (``OutboxBatchPlanner``): a task created offline never reaches the server as
/// `completed_at` alone. Other entities go on.
///
/// **Release.** Held ops become sendable again in the transaction that applies a successful
/// answer: the server answered this device with these credentials, so what blocked the
/// request is gone. Nothing is resent into a challenge or a missing sign-in, and a run
/// releases once. When released ops are blocked again (a proxy that only refuses requests
/// with ops), the next release waits ``SyncEngineConfiguration/heldRetryDelay``, doubling
/// to ``SyncEngineConfiguration/heldRetryMaximumDelay``; Retry releases at once.
///
/// **Ops failed before this version** are adopted once per store when their error names
/// the cause: every error above except a plain `contract()`. A plain `contract()` was also
/// recorded for refused requests, unsendable ops and `unknown_field`, so those stay failed
/// until Retry and do not hold later ops of their entity. An edit sent past them before
/// this version is not undone; Retry sends the older ops with their own clocks and the
/// winner rule settles each field.
enum HeldOps {
    static let key = "held_ops"

    /// `true` for a failure of the transport that held ops are recorded for.
    static func holds(_ error: AppError) -> Bool {
        !error.isTransient
    }

    /// `true` for a stored failure that only a held op can have (see the type's text).
    static func namesItsCause(_ error: AppError) -> Bool {
        switch error {
        case .challenge, .accessGate, .accessExpired, .accessDenied, .unauthorized, .expired, .insufficientScope:
            true
        case let .contract(serverVersion, minimumVersion):
            serverVersion != nil || minimumVersion != nil
        case .offline, .certificate, .tunnelUnavailable, .timeout, .rateLimited, .server:
            false
        }
    }

    /// Marks `ops` failed with `error` and holds them.
    static func hold(_ ops: [PendingOp], error: AppError, in tx: any LocalStoreTransaction) throws {
        guard !ops.isEmpty else { return }
        let held = try current(in: tx)
        try tx.markOpsFailed(ops.map(\.id), error: error)
        try write(held.map(\.id) + ops.map(\.id), in: tx)
    }

    /// The held ops that are still failed, in outbox order. Ops that were acknowledged,
    /// removed or made sendable by Retry leave the list.
    static func current(in tx: any LocalStoreTransaction) throws -> [PendingOp] {
        guard let data = try tx.syncMetadata(key) else {
            // Once per store: ops failed before this version.
            let adopted = try tx.pendingOps(.all, limit: nil).filter { op in
                if case let .failed(error) = op.status { return namesItsCause(error) }
                return false
            }
            try write(adopted.map(\.id), in: tx)
            return adopted
        }
        let listed = (try? JSONDecoder().decode([String].self, from: data)) ?? []
        guard !listed.isEmpty else { return [] }
        var held: [PendingOp] = []
        var seen = Set<OpID>()
        for id in listed.map({ OpID($0) }) where seen.insert(id).inserted {
            if let op = try tx.pendingOp(id), op.status.isFailed { held.append(op) }
        }
        if held.count != listed.count { try write(held.map(\.id), in: tx) }
        return held.sorted { $0.sequence < $1.sequence }
    }

    /// Makes the held ops sendable again; returns how many.
    static func release(in tx: any LocalStoreTransaction) throws -> Int {
        let held = try current(in: tx)
        guard !held.isEmpty else { return 0 }
        try tx.setStatus(.pending, ofOps: held.map(\.id))
        try write([], in: tx)
        return held.count
    }

    private static func write(_ ids: [OpID], in tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(JSONCoding.encode(ids.map(\.rawValue)), for: key)
    }
}
