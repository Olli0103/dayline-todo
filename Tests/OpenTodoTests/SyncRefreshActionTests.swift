import OpenTodoFeatures
import Testing
@testable import OpenTodo

/// Pull to refresh and ⌘R (``SyncRefreshAction``): a value that names the app's sync
/// triggers, so the views that read it are not invalidated with every update of the app's
/// root.
@Suite("Refresh action")
@MainActor
struct SyncRefreshActionTests {
    @Test("The refresh of the same sync triggers compares equal, another one's does not")
    func comparable() {
        let sync = SyncScheduler()
        #expect(SyncRefreshAction(sync: sync) == SyncRefreshAction(sync: sync))
        #expect(SyncRefreshAction(sync: sync) != SyncRefreshAction(sync: SyncScheduler()))
    }
}
