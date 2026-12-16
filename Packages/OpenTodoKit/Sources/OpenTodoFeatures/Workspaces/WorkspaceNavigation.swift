import OpenTodoModel

extension NavigationState {
    /// The navigation after the lists moved to `workspace`
    /// (``WorkspaceSwitcherModel/scopeID``): what survives a switch, for every tab.
    ///
    /// One task, one project and one label are read unfiltered
    /// (``WorkspaceScopedRepository``), so a detail left open anywhere would stay editable
    /// among another workspace's lists. Each tab's path therefore ends before its first
    /// project, task or label, and the scroll positions go with them: they are IDs too.
    ///
    /// Kept: the selected tab, the lists every workspace has (Completed, Filters &
    /// Labels, …) and the search text, whose results follow the workspace. A selected
    /// project or label opens the Inbox instead, as upstream does
    /// (openspec/specs/workspaces/spec.md v1.15.0).
    ///
    /// The same rule covers restoring: state stored in another workspace, or by a build
    /// that did not note the workspace, loses its objects once the scope is known. While it
    /// is not (`nil`), and while the workspace stays, nothing changes.
    ///
    /// - Parameter requested: A task opened from a notification or Spotlight before the
    ///   scope was known. Those open tasks of every workspace on purpose, so its detail
    ///   stays when it is the one on screen.
    public func entering(_ workspace: WorkspaceID?, keeping requested: TaskID? = nil) -> NavigationState {
        guard let workspace, workspace != self.workspace else { return self }
        var state = withoutObjectRoutes
        state.workspace = workspace
        state.searchQuery = searchQuery
        if selection == .projects {
            switch path(for: .projects).first {
            case .project?, .label?: state.selection = .inbox
            default: break
            }
        }
        if let requested, openTask == requested { state = state.opening(.task(requested)) }
        return state
    }
}
