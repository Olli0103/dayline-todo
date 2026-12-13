import Foundation
import Testing
@testable import OpenTodoModel

private let t0 = Date(timeIntervalSince1970: 1_773_223_200)

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")
private let family = Workspace(id: "ws-family", name: "Family", role: "member")

/// Projects: a tree in Work, a project of the default workspace by absence, one naming a
/// workspace this account is not in, and a sub-project whose own value disagrees with its
/// root's.
private let projects = [
    Project(id: "website", name: "Website", position: 1, workspaceID: "ws-work"),
    Project(id: "launch", name: "Launch", position: 2, parentID: "website"),
    Project(id: "deep", name: "Deep", position: 3, parentID: "launch", workspaceID: "ws-family"),
    Project(id: "garden", name: "Garden", position: 4),
    Project(id: "shared", name: "Shared with me", position: 5, workspaceID: "ws-someone-elses"),
    Project(id: "house", name: "House", position: 6, workspaceID: "ws-family"),
]

private func task(
    _ id: String, project: ProjectID? = nil, parent: TaskID? = nil, workspace: WorkspaceID? = nil,
    due: Due? = nil
) -> TaskItem {
    TaskItem(id: TaskID(id), title: id, due: due, projectID: project, parentID: parent, workspaceID: workspace, createdAt: t0)
}

@Suite("Workspaces: partition and scope (issue #196)")
struct WorkspacesTests {
    private let all = [personal, work, family]

    private var partition: WorkspacePartition { WorkspacePartition(workspaces: all, projects: projects) }

    @Test("Projects: default by absence, a foreign workspace reads as the default, a sub-project follows its root")
    func projectRules() {
        #expect(partition.workspace(ofProject: "website") == "ws-work")
        #expect(partition.workspace(ofProject: "launch") == "ws-work")
        #expect(partition.workspace(ofProject: "deep") == "ws-work", "its own value is ignored under a root")
        #expect(partition.workspace(ofProject: "garden") == "ws-personal")
        #expect(partition.workspace(ofProject: "shared") == "ws-personal")
        #expect(partition.workspace(ofProject: "house") == "ws-family")
        #expect(partition.workspace(ofProject: "unknown") == "ws-personal")
    }

    @Test("A missing parent ends the chain; a cycle stops")
    func parentChains() {
        let orphan = WorkspacePartition(
            workspaces: all,
            projects: [Project(id: "orphan", name: "Orphan", parentID: "gone", workspaceID: "ws-family")])
        #expect(orphan.workspace(ofProject: "orphan") == "ws-family")
        let cycle = WorkspacePartition(
            workspaces: all,
            projects: [
                Project(id: "a", name: "A", parentID: "b", workspaceID: "ws-work"),
                Project(id: "b", name: "B", parentID: "a", workspaceID: "ws-family"),
            ])
        let result = cycle.workspace(ofProject: "a")
        #expect(result == "ws-work" || result == "ws-family")
    }

    @Test("Tasks: the project's workspace, else the parent task's, else their own value")
    func taskRules() {
        let parentInWork = task("parent", workspace: "ws-work")
        let lookup: [TaskID: TaskItem] = ["parent": parentInWork]
        let parent = { (id: TaskID) in lookup[id] }
        #expect(partition.workspace(ofTask: task("a", project: "launch", workspace: "ws-family"), parent: parent) == "ws-work")
        #expect(partition.workspace(ofTask: task("b", parent: "parent"), parent: parent) == "ws-work")
        #expect(partition.workspace(ofTask: task("c", workspace: "ws-family"), parent: parent) == "ws-family")
        #expect(partition.workspace(ofTask: task("d"), parent: parent) == "ws-personal")
        #expect(partition.workspace(ofTask: task("e", workspace: "ws-gone"), parent: parent) == "ws-personal")
        // An unknown project: the task's own value decides, as upstream.
        #expect(partition.workspace(ofTask: task("f", project: "unknown", workspace: "ws-family"), parent: parent) == "ws-family")
        // A parent that is not found ends the chain at the task itself.
        #expect(partition.workspace(ofTask: task("g", parent: "missing", workspace: "ws-work"), parent: parent) == "ws-work")
    }

    @Test("Labels follow their own value")
    func labelRules() {
        #expect(partition.workspace(ofLabel: TaskLabel(id: "l", name: "errand", workspaceID: "ws-work")) == "ws-work")
        #expect(partition.workspace(ofLabel: TaskLabel(id: "m", name: "home")) == "ws-personal")
    }

    @Test("The switcher's order: the default first, then by name")
    func switcherOrder() {
        #expect([work, family, personal].sortedForSwitcher().map(\.id) == ["ws-personal", "ws-family", "ws-work"])
    }

    @Test("One workspace or none: nothing is filtered and the switcher has nothing to choose")
    func singleWorkspace() {
        for workspaces in [[], [personal]] {
            let scope = WorkspaceScope(workspaces: workspaces, projects: projects, chosen: "ws-work")
            #expect(!scope.isPartitioned)
            #expect(scope.current == nil)
            #expect(scope.projects(projects) == projects)
            #expect(scope.workspaceIDForNewItems == nil)
            let tasks = [task("x", workspace: "ws-work"), task("y")]
            #expect(scope.tasks(tasks) == tasks)
        }
    }

    @Test("The stored choice, else the default when it is gone or never made")
    func resolvingTheChoice() {
        #expect(WorkspaceScope(workspaces: all, projects: [], chosen: "ws-work").current == "ws-work")
        #expect(WorkspaceScope(workspaces: all, projects: [], chosen: "ws-left").current == "ws-personal")
        #expect(WorkspaceScope(workspaces: all, projects: [], chosen: nil).current == "ws-personal")
        // Before the default is known (never on a real server): the first in order.
        #expect(WorkspaceScope(workspaces: [work, family], projects: [], chosen: nil).current == "ws-family")
    }

    @Test("Projects, labels and tasks of the chosen workspace only")
    func filtering() {
        let scope = WorkspaceScope(workspaces: all, projects: projects, chosen: "ws-work")
        #expect(scope.projects(projects).map(\.id) == ["website", "launch", "deep"])
        let labels = [
            TaskLabel(id: "l1", name: "errand", workspaceID: "ws-work"), TaskLabel(id: "l2", name: "home"),
        ]
        #expect(scope.labels(labels).map(\.id) == ["l1"])
        let tasks = [
            task("in-project", project: "website"), task("inbox-work", workspace: "ws-work"),
            task("sub", parent: "inbox-work"), task("inbox-personal"), task("garden", project: "garden"),
            task("sub-elsewhere", parent: "listed-elsewhere"),
        ]
        let parents: [TaskID: TaskItem] = ["listed-elsewhere": task("listed-elsewhere", workspace: "ws-work")]
        #expect(scope.tasks(tasks, parents: parents).map(\.id) == ["in-project", "inbox-work", "sub", "sub-elsewhere"])
        #expect(scope.missingParents(of: tasks) == ["listed-elsewhere"])
        #expect(scope.missingParents(of: tasks, known: parents).isEmpty)
        #expect(scope.workspaceIDForNewItems == "ws-work")

        let home = WorkspaceScope(workspaces: all, projects: projects, chosen: "ws-personal")
        #expect(home.projects(projects).map(\.id) == ["garden", "shared"])
        #expect(home.tasks(tasks).map(\.id) == ["inbox-personal", "garden", "sub-elsewhere"])
        #expect(home.workspaceIDForNewItems == nil, "the default workspace writes nothing")
    }

    @Test("Today, Upcoming and the counts of the chosen workspace")
    func listsAndCounts() {
        let scope = WorkspaceScope(workspaces: all, projects: projects, chosen: "ws-work")
        let day = CalendarDay(year: 2026, month: 3, day: 12)
        let buckets = TodayBuckets(
            overdue: [task("late-work", project: "website"), task("late-home", project: "garden")],
            today: [task("today-home")], evening: [task("evening-work", workspace: "ws-work")])
        let filtered = scope.today(buckets)
        #expect(filtered.all.map(\.id) == ["late-work", "evening-work"])

        let days = [
            UpcomingDay(day: day, tasks: [task("home-only")]),
            UpcomingDay(day: day.adding(days: 1), tasks: [task("w", project: "launch"), task("h")]),
        ]
        let upcoming = scope.upcoming(days)
        #expect(upcoming.map(\.day) == [day.adding(days: 1)], "a day without tasks is dropped")
        #expect(upcoming.first?.tasks.map(\.id) == ["w"])

        let inbox = scope.tasks([task("i1", workspace: "ws-work"), task("i2")])
        let counts = scope.counts(
            OpenTaskCounts(inbox: 2, today: 4, overdue: 2, projects: ["website": 3, "garden": 1, "launch": 2]),
            inbox: inbox, today: filtered)
        #expect(counts == OpenTaskCounts(inbox: 1, today: 2, overdue: 1, projects: ["website": 3, "launch": 2]))
    }

    @Test("The untouched default name is translated, a renamed one is not")
    func defaultName() {
        #expect(personal.usesTranslatedDefaultName)
        #expect(!Workspace(id: "x", name: "Home", isDefault: true).usesTranslatedDefaultName)
        #expect(!Workspace(id: "y", name: "Personal").usesTranslatedDefaultName)
    }
}
