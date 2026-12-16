import OpenTodoModel
import OpenTodoRepository

/// The account's activity, for the workspace this device shows.
extension WorkspaceScopedRepository: ActivityReporting {
    public func activity(
        _ query: ActivityQuery, in workspace: WorkspaceID?, after cursor: ActivityCursor?
    ) async throws -> ActivityPage {
        guard let base = base as? any ActivityReporting else { throw ActivityReportError.noServer }
        if let cursor { return try await base.activity(query, in: cursor.workspaceID, after: cursor) }
        return try await base.activity(query, in: try await shown(workspace), after: nil)
    }

    public func deviceActivity(_ query: ActivityQuery, in workspace: WorkspaceID?) async throws -> [ActivityEvent] {
        guard let base = base as? any ActivityReporting else { throw ActivityReportError.noServer }
        return try await base.deviceActivity(query, in: try await shown(workspace))
    }

    /// `workspace`, or the chosen one once the workspaces are known. Waits for them instead
    /// of reading everything (``currentScope()`` starts with that), so an early launch never
    /// shows another workspace's changes.
    private func shown(_ workspace: WorkspaceID?) async throws -> WorkspaceID? {
        if let workspace { return workspace }
        for await scope in scopes() { return scope.current }
        throw CancellationError()
    }
}
