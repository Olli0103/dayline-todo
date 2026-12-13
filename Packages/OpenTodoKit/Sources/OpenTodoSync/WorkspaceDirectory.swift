import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The account's workspaces as the last sync exchange listed them (issue #196), kept in
/// `sync_meta` beside the cursor so that the switcher works offline.
///
/// "Workspaces (`workspaces`) are a directory, not a sync scope … Every exchange returns
/// `workspaces: [...]`; devices replace their cached copy each time" (upstream
/// docs/sync.md v1.15.0, "Sharing scopes"). They are never ops: they change through REST
/// routes this client does not call.
package enum WorkspaceDirectory {
    /// The `sync_meta` key.
    static let key = "workspaces"

    /// The stored directory; empty before the first exchange that listed one, and for a
    /// value that does not decode.
    package static func read(_ tx: any LocalStoreTransaction) throws -> [Workspace] {
        guard let data = try tx.syncMetadata(key) else { return [] }
        return (try? JSONDecoder().decode([Workspace].self, from: data)) ?? []
    }

    /// Replaces the stored directory with an answer's `workspaces`. Entries without an ID
    /// are left out; an entry without a name keeps an empty one.
    static func store(_ entries: [SyncResponse.WorkspaceEntry], in tx: any LocalStoreTransaction) throws {
        var seen: Set<String> = []
        let workspaces = entries.compactMap { entry -> Workspace? in
            guard let id = entry.id, !id.isEmpty, seen.insert(id).inserted else { return nil }
            return Workspace(
                id: WorkspaceID(id), name: entry.name ?? "", color: entry.color, icon: entry.icon,
                isDefault: entry.isDefault ?? false, role: entry.role)
        }
        try tx.setSyncMetadata(JSONCoding.encode(workspaces), for: key)
    }
}
