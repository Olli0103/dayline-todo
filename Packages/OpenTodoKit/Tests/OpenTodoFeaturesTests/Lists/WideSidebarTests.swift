import Testing
import OpenTodoFeatures
import OpenTodoModel

/// The sidebar of a wide iPhone window (iPhone Duo open, issue #314) and the tab bar share
/// one navigation state: unfolding and folding keep the list and the open task.
@Suite("Wide sidebar")
struct WideSidebarTests {
    @Test("Filters keep the selected task across size changes and drop it for another account")
    func filters() {
        var state = NavigationState(selection: .today).selectingWideSidebarItem(.filters)
        state.setWideColumnPath([.task("t1")])
        #expect(state.path(for: .projects) == [.filters, .task("t1")])
        #expect(state.wideSidebarItem == .filters)
        #expect(state.withoutObjectRoutes.path(for: .projects) == [.filters])
        #expect(SidebarItem(rawValue: SidebarItem.filters.rawValue) == .filters)
    }

    @Test("Reports keep the selected task across size changes and drop it for another account")
    func reporting() {
        var state = NavigationState(selection: .today).selectingWideSidebarItem(.reporting)
        state.setWideColumnPath([.task("t1")])
        #expect(state.path(for: .projects) == [.reporting, .task("t1")])
        #expect(state.wideSidebarItem == .reporting)
        #expect(state.withoutObjectRoutes.path(for: .projects) == [.reporting])
        #expect(SidebarItem(rawValue: SidebarItem.reporting.rawValue) == .reporting)
    }

    @Test("Each tab is its own row; the Projects tab is the project, label or Completed it opened")
    func items() {
        #expect(NavigationState(selection: .inbox).wideSidebarItem == .inbox)
        #expect(NavigationState(selection: .today).wideSidebarItem == .today)
        #expect(NavigationState(selection: .upcoming).wideSidebarItem == .upcoming)
        #expect(NavigationState(selection: .search).wideSidebarItem == .search)
        #expect(NavigationState(selection: .projects).wideSidebarItem == nil)

        var state = NavigationState(selection: .projects)
        state.setPath([.project("p1"), .task("t1")], for: .projects)
        #expect(state.wideSidebarItem == .project("p1"))
        state.setPath([.label("l1")], for: .projects)
        #expect(state.wideSidebarItem == .label("l1"))
        state.setPath([.completed, .task("t2")], for: .projects)
        #expect(state.wideSidebarItem == .completed)
    }

    @Test("Choosing a tab keeps its path, as the tab bar does")
    func choosingTab() {
        var state = NavigationState(selection: .inbox)
        state.setPath([.task("t1")], for: .today)
        let today = state.selectingWideSidebarItem(.today)
        #expect(today.selection == .today)
        #expect(today.path(for: .today) == [.task("t1")])
        #expect(today.openTask == "t1")
        #expect(today.wideColumnPath == [], "The task stands beside the list, not on top of it")
    }

    @Test("Choosing a project opens it in the Projects tab; choosing it again keeps the open task")
    func choosingProject() {
        let state = NavigationState(selection: .today)
        var project = state.selectingWideSidebarItem(.project("p1"))
        #expect(project.selection == .projects)
        #expect(project.path(for: .projects) == [.project("p1")])
        #expect(project.wideColumnPath == [])

        project.setWideColumnPath([.task("t1")])
        #expect(project.path(for: .projects) == [.project("p1"), .task("t1")])
        #expect(project.selectingWideSidebarItem(.project("p1")).path(for: .projects) == [.project("p1"), .task("t1")])

        let other = project.selectingWideSidebarItem(.project("p2"))
        #expect(other.path(for: .projects) == [.project("p2")])
        let completed = project.selectingWideSidebarItem(.completed)
        #expect(completed.path(for: .projects) == [.completed])
        #expect(completed.wideSidebarItem == .completed)
        let label = project.selectingWideSidebarItem(.label("l1"))
        #expect(label.path(for: .projects) == [.label("l1")])
    }

    @Test("Folding after unfolding: the tab bar shows the same project and task")
    func foldingKeepsTheTask() {
        // Unfolded: Work chosen in the sidebar, a task opened in the list column.
        var state = NavigationState(selection: .inbox).selectingWideSidebarItem(.project("work"))
        state.setWideColumnPath([.task("t1")])
        // Folded: the Projects tab with Work and the task on its stack.
        #expect(state.selection == .projects)
        #expect(state.path(for: .projects) == [.project("work"), .task("t1")])
        // And the state survives a relaunch.
        #expect(NavigationState.decoded(from: state.encoded()) == state)
    }

    @Test("The Projects list with nothing open: the column shows it with its whole path")
    func projectsList() {
        var state = NavigationState(selection: .projects)
        #expect(state.wideColumnPath == [])
        // A project opened from the list in the column becomes the sidebar's row.
        state.setWideColumnPath([.project("p1")])
        #expect(state.wideSidebarItem == .project("p1"))
        #expect(state.wideColumnPath == [])
        // A task on another tab is the end of that tab's path.
        var inbox = NavigationState(selection: .inbox)
        inbox.inspectWideTask("t1")
        #expect(inbox.path(for: .inbox) == [.task("t1")])
        inbox.inspectWideTask(nil)
        #expect(inbox.path(for: .inbox) == [])
    }

    @Test("Assigned to me is a row, as on the Mac; folded it is the Projects tab's (issue #334)")
    func assignedToMe() {
        var state = NavigationState(selection: .today).selectingWideSidebarItem(.assigned)
        #expect(state.selection == .projects)
        #expect(state.wideSidebarItem == .assigned)
        state.setWideColumnPath([.task("t1")])
        #expect(state.openTask == "t1")
        #expect(state.wideColumnPath == [])
        // Folded: the Projects tab with Assigned to me and the task on its stack.
        #expect(state.path(for: .projects) == [.assigned, .task("t1")])
        // Opened from the Projects list in the column, its row is selected too.
        var fromList = NavigationState(selection: .projects)
        fromList.setWideColumnPath([.assigned])
        #expect(fromList.wideSidebarItem == .assigned)
        #expect(fromList.wideColumnPath == [])
        // Choosing a project in the sidebar replaces it.
        let project = state.selectingWideSidebarItem(.project("p1"))
        #expect(project.path(for: .projects) == [.project("p1")])
    }

    @Test("The project overview stays on the Projects row, with a project opened from it on top")
    func projectOverview() {
        var state = NavigationState(selection: .projects)
        state.setWideColumnPath([.projectOverview, .project("p1")])
        #expect(state.path(for: .projects) == [.projectOverview, .project("p1")])
        #expect(state.wideSidebarItem == nil)
        #expect(state.wideColumnPath == [.projectOverview, .project("p1")])
        #expect(state.withoutObjectRoutes.path(for: .projects) == [.projectOverview])
        #expect(NavigationState.decoded(from: state.encoded()) == state)

        let project = state.selectingWideSidebarItem(.project("p2"))
        #expect(project.path(for: .projects) == [.project("p2")])
    }

    @Test("A task opens beside its list: the column keeps its path and the next task replaces it")
    func inspector() {
        var state = NavigationState(selection: .projects)
        state.setWideColumnPath([.projectOverview, .project("p1")])
        state.inspectWideTask("t1")
        #expect(state.openTask == "t1")
        #expect(state.wideColumnPath == [.projectOverview, .project("p1")])
        state.inspectWideTask("t2")
        #expect(state.path(for: .projects) == [.projectOverview, .project("p1"), .task("t2")])
        // The column's stack writes its path back as it is: the task stays open.
        state.setWideColumnPath(state.wideColumnPath)
        #expect(state.openTask == "t2")
        // Back to another list: its task closes with it.
        state.setWideColumnPath([.projectOverview])
        #expect(state.openTask == nil)
        #expect(state.path(for: .projects) == [.projectOverview])
    }

    @Test("Tasks stacked in a narrow window are one inspector in a wide one, and close together")
    func stackedTasks() {
        var state = NavigationState(selection: .today)
        state = state.opening(.task("t1")).opening(.task("t2"))
        #expect(state.path(for: .today) == [.task("t1"), .task("t2")])
        #expect(state.openTask == "t2")
        #expect(state.wideColumnPath == [])
        state.inspectWideTask(nil)
        #expect(state.path(for: .today) == [])
    }

    @Test("The project of the sidebar row stays when its task closes")
    func closingInProject() {
        var state = NavigationState(selection: .today).selectingWideSidebarItem(.project("p1"))
        state.inspectWideTask("t1")
        #expect(state.path(for: .projects) == [.project("p1"), .task("t1")])
        state.inspectWideTask(nil)
        #expect(state.wideSidebarItem == .project("p1"))
        #expect(state.path(for: .projects) == [.project("p1")])
    }
}

@Suite("Wide sidebar visibility")
struct WideSidebarVisibilityTests {
    private func visibility(width: Double, prefersSidebar: Bool = true) -> WideSidebarVisibility {
        var visibility = WideSidebarVisibility(prefersSidebar: prefersSidebar)
        visibility.layoutChanged(width: width, sidebarWidth: 288)
        return visibility
    }

    @Test("A wide window has room for the sidebar, the list and the task", arguments: [1_032.0, 1_180, 1_376])
    func roomForAll(_ width: Double) {
        var visibility = visibility(width: width)
        visibility.inspectorChanged(isShown: true)
        #expect(visibility.isShown)
    }

    @Test("A narrow window puts the sidebar away while a task is open", arguments: [744.0, 820, 951])
    func crowded(_ width: Double) {
        var visibility = visibility(width: width)
        #expect(visibility.isShown)
        visibility.inspectorChanged(isShown: true)
        #expect(!visibility.isShown)
        #expect(visibility.prefersSidebar, "The choice is kept for the next launch")
        visibility.inspectorChanged(isShown: false)
        #expect(visibility.isShown)
    }

    @Test("Resizing with a task open hides and shows the sidebar")
    func resizing() {
        var visibility = visibility(width: 1_180)
        visibility.inspectorChanged(isShown: true)
        visibility.layoutChanged(width: 820, sidebarWidth: 288)
        #expect(!visibility.isShown)
        visibility.layoutChanged(width: 1_180, sidebarWidth: 288)
        #expect(visibility.isShown)
        // The wider sidebar of the accessibility text sizes needs more room.
        visibility.layoutChanged(width: 1_032, sidebarWidth: 384)
        #expect(!visibility.isShown)
    }

    @Test("Showing the sidebar where it has no room asks to close the task")
    func showingClosesTask() {
        var visibility = visibility(width: 820)
        visibility.inspectorChanged(isShown: true)
        let closesTask1 = visibility.userChanged(to: true)
        #expect(closesTask1)
        visibility.inspectorChanged(isShown: false)
        #expect(visibility.isShown)
    }

    @Test("With a task open, the sidebar waits for the window's width")
    func undecidedBeforeTheFirstLayout() {
        // Turning a phone or widening a window brings the layout in with a task open; the
        // split view takes its first columns as the user's and closed the task (audit E-2).
        var visibility = WideSidebarVisibility()
        #expect(visibility.isDecided, "Without a task the choice alone decides")
        visibility.inspectorChanged(isShown: true)
        #expect(!visibility.isDecided)
        visibility.layoutChanged(width: 956, sidebarWidth: 288)
        #expect(visibility.isDecided)
        #expect(!visibility.isShown)
        // The text size alone says nothing about the width.
        var other = WideSidebarVisibility()
        other.inspectorChanged(isShown: true)
        other.layoutChanged(sidebarWidth: 384)
        #expect(!other.isDecided)
    }

    @Test(
        "The inspector grows with the text size, up to half the window",
        arguments: [
            // An iPad Pro 13" in landscape: the usual width, xxxLarge, and AX5 held at half.
            (1_376.0, 340.0, 340.0), (1_376, 459, 459), (1_376, 1_054, 688),
            // An iPad mini in portrait: half the window.
            (744, 459, 372),
            // A narrow window: the list keeps its least width, the inspector its usual one.
            (700, 459, 340),
        ])
    func inspectorWidth(_ width: Double, _ scaled: Double, _ expected: Double) {
        var visibility = WideSidebarVisibility()
        visibility.layoutChanged(width: width, sidebarWidth: 288, inspectorWidth: scaled)
        #expect(visibility.inspectorWidth == expected)
    }

    @Test("The inspector is never narrower than usual, also before the first layout")
    func inspectorAtLeastUsual() {
        var visibility = WideSidebarVisibility()
        #expect(visibility.inspectorWidth == WideSidebarVisibility.usualInspectorWidth)
        visibility.layoutChanged(width: 1_180, sidebarWidth: 288, inspectorWidth: 300)
        #expect(visibility.inspectorWidth == WideSidebarVisibility.usualInspectorWidth)
    }

    @Test("A wider inspector puts the sidebar away sooner")
    func widerInspectorCrowds() {
        var visibility = visibility(width: 1_180)
        visibility.inspectorChanged(isShown: true)
        #expect(visibility.isShown)
        // The text size only: the window's width stays.
        visibility.layoutChanged(sidebarWidth: 288, inspectorWidth: 600)
        #expect(visibility.inspectorWidth == 590)
        #expect(!visibility.isShown)
    }

    @Test("A hidden sidebar stays hidden, whatever opens or closes")
    func hiddenStays() {
        var visibility = visibility(width: 1_180)
        let closesTask2 = visibility.userChanged(to: false)
        #expect(!closesTask2)
        #expect(!visibility.prefersSidebar)
        visibility.inspectorChanged(isShown: true)
        visibility.inspectorChanged(isShown: false)
        #expect(!visibility.isShown)
        let closesTask3 = visibility.userChanged(to: true)
        #expect(!closesTask3, "There is room, so nothing closes")
        #expect(visibility.isShown)
    }
}
