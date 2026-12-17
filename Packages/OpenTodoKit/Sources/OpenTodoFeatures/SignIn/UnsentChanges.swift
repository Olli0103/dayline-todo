import OpenTodoRepository

/// The changes that deleting an account's local data would lose: what the sign-out
/// question and the account-switch question (issue #154) count.
public enum UnsentChanges {
    /// Pending, failed and refused changes of `repository`, read fresh from the store
    /// (``LiveRepository/unsentChangeCount()``; the status stream's count can be a moment
    /// old and leaves refused changes out). Fixture data counts its outbox; 0 for any other
    /// repository.
    /// - Returns: `nil` when the store could not be read: nobody knows what would be lost,
    ///   which is not "nothing" (audit B-7).
    public static func count(in repository: any Repository) async -> Int? {
        // A window's repository filters by workspace (issue #196); the count is the account's.
        let repository = repository.unscoped
        if let live = repository as? LiveRepository {
            if let count = try? await live.unsentChangeCount() { return count }
            return try? await live.statusSnapshot().pendingChangeCount
        }
        if let fixtures = repository as? FixtureRepository {
            return await fixtures.statusSnapshot().pendingChangeCount
        }
        return 0
    }
}
