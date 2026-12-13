import Foundation
import OpenTodoPersistence
import OpenTodoSync

/// A string field of the account's `user_prefs` row (``UserPreferences/entity``) that this
/// client also writes: Settings' "Complete subtasks with parent" (issue #148,
/// ``CompleteSubtasksPreference``) and "Show tasks assigned to others" (issue #159,
/// ``TodayAssigneesPreference``). Each is written as one ordinary op on that row, as the web
/// app does (upstream web/src/lib/userPrefs.ts v1.15.0), and arrives from other devices
/// through sync as a register.
enum SyncedUserPreference {
    /// The field's string value: a change made on this device and not confirmed yet wins
    /// over the stored register, so a switch applies at once, offline too. A refused change
    /// does not count: the server's value stands. `nil` without a value and for a value
    /// that is not a string.
    static func value(of field: String, in store: any LocalStore) async throws -> String? {
        let value = try await store.write { tx in
            let unconfirmed = try tx.pendingOps(.entity(UserPreferences.entity), limit: nil)
                .filter { $0.field == field && !$0.status.isRejected }
                .max { $0.sequence < $1.sequence }
            return try unconfirmed?.value ?? tx.fieldRegister(UserPreferences.entity, field: field)?.value
        }
        guard let value else { return nil }
        return try? JSONDecoder().decode(String.self, from: value)
    }

    /// The op that writes `value` to `field`.
    static func op(_ field: String, _ value: String) throws -> LocalOp {
        LocalOp(entity: UserPreferences.entity, field: field, value: try JSONEncoder().encode(value))
    }
}

/// The account's `user_prefs.today_assignees` (issue #159), as ``LiveRepository`` reads it
/// for ``Repository/showsOthersTasks()`` and writes it for
/// ``Repository/setShowsOthersTasks(_:)``.
///
/// "The option SHALL be a synced preference of the account, `user_prefs.today_assignees`:
/// `all` turns it on; empty, `mine` and any other value read as off and SHALL not be
/// rewritten. Choosing the item SHALL write one operation locally first: it SHALL work
/// offline, reach the account's other devices with sync and converge by last-writer-wins"
/// (upstream openspec/specs/task-assignment/spec.md v1.15.0). The web app writes `"all"` or
/// `"mine"` (`setOthersTasksShown`, web/src/lib/userPrefs.ts); the server keeps it as a
/// string field of `user_prefs` (internal/sync/ops.go).
enum TodayAssigneesPreference {
    /// The register's field name.
    static let field = "today_assignees"

    /// `true` only for the string `"all"`.
    static func showsOthersTasks(in store: any LocalStore) async throws -> Bool {
        try await SyncedUserPreference.value(of: field, in: store) == "all"
    }

    /// The op that writes the choice: `"all"` shows others' tasks, `"mine"` hides them.
    static func op(shows: Bool) throws -> LocalOp {
        try SyncedUserPreference.op(field, shows ? "all" : "mine")
    }
}
