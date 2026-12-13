import Foundation
import OpenTodoModel

// The `workspace_id` of tasks, projects and labels from their synced registers (issue
// #196). Shared by the store's migration v10 (back-fill) and the sync engine's row
// materializer, so both derive the same values.

extension SyncedRows {
    /// A `workspace_id` value: a workspace ID, or `null` (and `""`) for the account's
    /// default workspace ("absent or null `workspace_id` means the default workspace",
    /// upstream web/src/lib/workspaces.ts v1.15.0).
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that is not a string or
    ///   `null`; `field` names the field in the error, never the value.
    package static func workspaceID(_ value: Data, field: String) throws -> WorkspaceID? {
        let text: String?
        do {
            text = try JSONDecoder().decode(String?.self, from: value)
        } catch {
            throw LocalStoreError.corruptValue(field)
        }
        guard let text, !text.isEmpty else { return nil }
        return WorkspaceID(text)
    }
}

// The `archived` of projects from their synced register (issue #418). Shared by the
// store's migration v18 (back-fill) and the sync engine's row materializer.

extension SyncedRows {
    /// An `archived` value: a boolean; `null` reads as not archived (upstream
    /// docs/sync.md v1.15.0, "Schema (v1)": `project.archived`, boolean).
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that is neither; `field`
    ///   names the field in the error, never the value.
    package static func isArchived(_ value: Data, field: String) throws -> Bool {
        do {
            return try JSONDecoder().decode(Bool?.self, from: value) ?? false
        } catch {
            throw LocalStoreError.corruptValue(field)
        }
    }
}
