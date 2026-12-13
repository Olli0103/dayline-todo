import Foundation
import OpenTodoModel

// The `assignee_id` of tasks from their synced registers (issue #159). Shared by the
// store's migration v11 (back-fill) and the sync engine's row materializer, so both derive
// the same values.

extension SyncedRows {
    /// An `assignee_id` value: an account ID, or `null` (and `""`) for nobody ("`assignee_id`
    /// (account id or null)", upstream docs/sync.md v1.15.0, "Schema (v1)").
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that is not a string or
    ///   `null`; `field` names the field in the error, never the value.
    package static func assigneeID(_ value: Data, field: String) throws -> UserID? {
        let text: String?
        do {
            text = try JSONDecoder().decode(String?.self, from: value)
        } catch {
            throw LocalStoreError.corruptValue(field)
        }
        guard let text, !text.isEmpty else { return nil }
        return UserID(text)
    }
}
