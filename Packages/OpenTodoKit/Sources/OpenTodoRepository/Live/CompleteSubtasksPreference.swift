import Foundation
import OpenTodoPersistence
import OpenTodoSync

/// The account's `user_prefs.complete_subtasks` (issues #136 and #148), as ``LiveRepository``
/// reads it for ``Repository/keepsOpenSubtasks()`` and writes it for
/// ``Repository/setKeepsOpenSubtasks(_:)``.
///
/// "the synced preference `user_prefs.complete_subtasks` is empty by default (complete
/// them) and `keep` completes only the parent; an unknown value reads as empty" (upstream
/// openspec/specs/subtasks/spec.md v1.15.0, "Completing a parent"). Like the other
/// `user_prefs` fields it arrives through sync and is kept as a register of the row
/// ``UserPreferences/entity``. Settings' switch writes it as one ordinary op on that row,
/// `"keep"` or `""`, as the web app does (`setKeepOpenSubtasks`, upstream
/// web/src/lib/userPrefs.ts v1.15.0); the server accepts it as a string field of
/// `user_prefs` (internal/sync/ops.go v1.15.0). REST's `/api/v1/me` `keep_open_subtasks` is
/// the same field as a boolean (internal/httpapi/auth_handlers.go v1.15.0); this client
/// does not read it.
enum CompleteSubtasksPreference {
    /// The register's field name.
    static let field = "complete_subtasks"

    /// `true` when the value is the string `"keep"`; `false` without a value, for any
    /// other value and for a value that is not a string. A change made on this device and
    /// not confirmed yet wins over the stored register, so the switch applies at once,
    /// offline too ("The choice SHALL apply on every device after sync and offline as soon
    /// as it is made", openspec/specs/subtasks/spec.md v1.15.0). A refused change does not
    /// count: the server's value stands.
    static func keepsOpenSubtasks(in store: any LocalStore) async throws -> Bool {
        try await SyncedUserPreference.value(of: field, in: store) == "keep"
    }

    /// The op that writes the choice: `"keep"` keeps open subtasks, `""` (the default)
    /// completes them with their parent.
    static func op(keeps: Bool) throws -> LocalOp {
        try SyncedUserPreference.op(field, keeps ? "keep" : "")
    }
}
