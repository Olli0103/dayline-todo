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
        #expect(today.wideColumnPath == [.task("t1")])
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
        // A task path on another tab is the column path as it is.
        var inbox = NavigationState(selection: .inbox)
        inbox.setWideColumnPath([.task("t1")])
        #expect(inbox.path(for: .inbox) == [.task("t1")])
        inbox.setWideColumnPath([])
        #expect(inbox.path(for: .inbox) == [])
    }

    @Test("Assigned to me is a row, as on the Mac; folded it is the Projects tab's (issue #334)")
    func assignedToMe() {
        var state = NavigationState(selection: .today).selectingWideSidebarItem(.assigned)
        #expect(state.selection == .projects)
        #expect(state.wideSidebarItem == .assigned)
        state.setWideColumnPath([.task("t1")])
        #expect(state.wideColumnPath == [.task("t1")])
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
}
