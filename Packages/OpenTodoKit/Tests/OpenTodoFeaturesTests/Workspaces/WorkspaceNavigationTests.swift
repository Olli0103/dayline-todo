import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing

/// What the iPhone and iPad navigation keeps when the lists move to another workspace.
@Suite("Navigation across workspaces")
struct WorkspaceNavigationTests {
    /// The state of a window that already shows `workspace`.
    private func state(
        in workspace: WorkspaceID = "home", selection: Destination = .today,
        paths: [Destination: [ListRoute]] = [:]
    ) -> NavigationState {
        var state = NavigationState(selection: selection).entering(workspace)
        for (destination, path) in paths { state.setPath(path, for: destination) }
        return state
    }

    @Test("A task's detail closes in every tab; the selected tab stays", arguments: Destination.allCases)
    func detailsCloseInEveryTab(_ selection: Destination) {
        let paths = Dictionary(
            uniqueKeysWithValues: Destination.allCases.map { ($0, [ListRoute.task(TaskID("\($0.rawValue)-task"))]) })
        let switched = state(selection: selection, paths: paths).entering("work")

        #expect(switched.paths.isEmpty)
        #expect(switched.selection == selection)
        #expect(switched.workspace == "work")
    }

    @Test(
        "Lists every workspace has stay open; what was opened on top of them closes",
        arguments: [ListRoute.completed, .trash, .projectOverview, .assigned, .filters, .reporting])
    func sharedListsStay(_ list: ListRoute) {
        for object in [ListRoute.task("t"), .project("p"), .label("l")] {
            let open = state(selection: .projects, paths: [.projects: [list, object, .task("t2")]])
            let switched = open.entering("work")
            #expect(switched.path(for: .projects) == [list])
            #expect(switched.selection == .projects)
        }
    }

    @Test(
        "A selected project or label opens the Inbox at its root",
        arguments: [ListRoute.project("p"), .label("l")])
    func selectedObjectOpensInbox(_ object: ListRoute) {
        let open = state(selection: .projects, paths: [.projects: [object, .task("t")], .inbox: [.task("t2")]])
        let switched = open.entering("work")
        #expect(switched.selection == .inbox)
        #expect(switched.wideSidebarItem == .inbox)
        #expect(switched.paths.isEmpty)
    }

    @Test("A project open behind another tab closes without changing the tab")
    func projectBehindAnotherTab() {
        let switched = state(paths: [.projects: [.project("p"), .task("t")]]).entering("work")
        #expect(switched.selection == .today)
        #expect(switched.selectingWideSidebarItem(.projects).wideColumnPath.isEmpty)
    }

    @Test("The search text stays; scroll positions, which are task and project IDs, go")
    func searchAndAnchors() {
        var open = state(selection: .search, paths: [.search: [.task("t")]])
        open.searchQuery = "milk"
        open.setScrollAnchor("t", for: .today)
        let switched = open.entering("work")
        #expect(switched.searchQuery == "milk")
        #expect(switched.scrollAnchors.isEmpty)
    }

    @Test("Switching back doesn't bring a closed detail back")
    func switchingBack() {
        let back = state(paths: [.today: [.task("t")]]).entering("work").entering("home")
        #expect(back == state())
    }

    @Test("The same workspace, and one not known yet, change nothing", arguments: [WorkspaceID("home"), nil])
    func nothingChanges(_ workspace: WorkspaceID?) {
        let open = state(selection: .projects, paths: [.projects: [.project("p"), .task("t")]])
        #expect(open.entering(workspace) == open)
    }

    @Test("A switch isn't the user closing a detail: the focus doesn't go to the old task's row")
    func switchIsNotAClosedDetail() {
        let open = state(paths: [.today: [.task("t")]])
        #expect(open.entering("work").closedTask(since: open) == nil)
        #expect(open.entering("home").closedTask(since: open) == nil)
    }

    // MARK: - Restoring

    @Test("Restored in its own workspace the state comes back whole; in another only its lists do")
    func restoring() {
        let owner = RouteOwner.fixtures
        let open = state(
            selection: .inbox, paths: [.inbox: [.task("t")], .projects: [.completed, .task("t2")]])
        let restored = NavigationState.decoded(from: open.encoded(for: owner), for: owner)

        #expect(restored.entering("home") == open)
        let other = restored.entering("work")
        #expect(other.selection == .inbox)
        #expect(other.paths == [.projects: [.completed]])
        // What the window stores after the switch has nothing stale either.
        #expect(NavigationState.decoded(from: other.encoded(for: owner), for: owner) == other)
    }

    @Test("State stored before the workspace was noted still decodes, without its objects once one is known")
    func restoringWithoutWorkspace() throws {
        var old = NavigationState(selection: .inbox)
        old.setPath([.task("t")], for: .inbox)
        let data = try #require(old.encoded(for: .fixtures))
        #expect(!String(decoding: data, as: UTF8.self).contains("workspace"), "Stored as earlier builds did")

        let restored = NavigationState.decoded(from: data, for: .fixtures)
        #expect(restored == old, "A server without workspaces: nothing is dropped")
        #expect(restored.entering("home").paths.isEmpty)
        #expect(restored.entering("home").selection == .inbox)
    }

    @Test("A task opened from a notification during launch outlasts the stale state under it")
    func requestDuringLaunch() {
        let stale = state(selection: .projects, paths: [.projects: [.project("p")], .today: [.task("t")]])
        let opened = stale.opening(.task("asked")).entering("work", keeping: "asked")
        #expect(opened.openTask == "asked")
        #expect(opened.paths == [.inbox: [.task("asked")]])

        // Closed again before the workspace was known: it doesn't come back.
        #expect(stale.entering("work", keeping: "asked").paths.isEmpty)
    }
}
