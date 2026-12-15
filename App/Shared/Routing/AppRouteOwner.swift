import OpenTodoFeatures
import SwiftUI

extension RouteOwner {
    /// Whose data the windows show (issue #54): the signed-in account by its local ID,
    /// else the demo data (a live launch while signed out) or the fixtures. The same three
    /// cases as the key the chosen workspace is kept under (`AppAccounts`).
    @MainActor
    init(_ accounts: AppAccounts) {
        if accounts.session?.repository != nil, let account = accounts.session?.account {
            self = .account(account.id)
        } else if accounts.mode == .live {
            self = .demo
        } else {
            self = .fixtures
        }
    }
}

extension EnvironmentValues {
    @Entry var repositoryUndoScope: RepositoryUndoScope?

    /// Whose data `repository` holds, set at the app root next to it. Previews and
    /// snapshots, which set neither, are on the fixtures.
    @Entry var routeOwner: RouteOwner = .fixtures
}
