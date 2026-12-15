import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

// Filters & Labels on fixed, invented data: Wednesday 11 March 2026 (Fixtures.referenceDate).
//
//   swift test --package-path Packages/OpenTodoKit --filter OpenTodoFeaturesTests.Filters
//
// runs this suite and FiltersContractTests on macOS or Linux; no app, simulator or network.

private let now = Fixtures.referenceDate
private let today = CalendarDay(now, in: Fixtures.referenceCalendar)
private let me: UserID = "u-me"
private let alex: UserID = "u-alex"

private func task(
    _ id: TaskID, due: Int? = nil, deadline: Int? = nil, start: StartValue? = nil, priority: Int = 4,
    labels: [LabelID] = [], project: ProjectID? = nil, workspace: WorkspaceID? = nil, assignee: UserID? = nil,
    completed: Bool = false, position: Double = 0
) -> TaskItem {
    TaskItem(
        id: id, title: id.rawValue, due: due.map { .allDay(today.adding(days: $0)) }, priority: priority,
        deadline: deadline.map { today.adding(days: $0) }, start: start, labelIDs: labels,
        completedAt: completed ? now : nil, projectID: project, workspaceID: workspace, assigneeID: assignee,
        createdAt: now, position: position)
}

private let projects = [
    Project(id: "home", name: "Home", position: 1),
    Project(id: "attic", name: "Attic", position: 2, isArchived: true),
    Project(id: "shared", name: "Renovation", position: 3),
    Project(id: "viewed", name: "Family calendar", position: 4),
    Project(id: "old-shared", name: "Old flat", position: 5, isArchived: true),
    Project(id: "client", name: "Client", position: 6, workspaceID: "ws-work"),
]

private let labels = [
    TaskLabel(id: "errand", name: "Errand", position: 1),
    TaskLabel(id: "cafe", name: "Café", position: 2),
    TaskLabel(id: "invoice", name: "Invoice", position: 3, workspaceID: "ws-work"),
]

private let team = Team(
    me: me,
    memberships: [
        ProjectMembership(
            projectID: "shared", role: .editor,
            members: [ProjectMember(id: me, name: "Robin"), ProjectMember(id: alex, name: "Alex")]),
        ProjectMembership(
            projectID: "viewed", role: .viewer,
            members: [ProjectMember(id: me, name: "Robin"), ProjectMember(id: alex, name: "Alex")]),
        ProjectMembership(projectID: "old-shared", role: .editor, members: [ProjectMember(id: alex, name: "Alex")]),
    ])

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")

private let sample: [TaskItem] = [
    // No project.
    task("inbox-p1", priority: 1, labels: ["errand"], position: 1),
    task("inbox-plain", labels: ["errand", "cafe"], position: 2),
    task("inbox-work-p1", priority: 1, labels: ["invoice"], workspace: "ws-work", position: 3),
    // Home.
    task("home-overdue", due: -2, project: "home"),
    task("home-deadline-passed", deadline: -1, project: "home"),
    task("home-today-p2", due: 0, priority: 2, project: "home"),
    task("home-deadline-today", deadline: 0, project: "home"),
    task("home-started", start: .date(today.adding(days: -1)), project: "home"),
    task("home-someday-p1", start: .someday, priority: 1, project: "home"),
    task("home-later-p3", due: 3, priority: 3, project: "home"),
    task("home-done-p1", due: 0, priority: 1, labels: ["errand"], project: "home", completed: true),
    // Archived.
    task("attic-overdue-p1", due: -1, priority: 1, labels: ["errand"], project: "attic"),
    task("attic-today", due: 0, labels: ["errand"], project: "attic"),
    task("old-open", project: "old-shared"),
    // Shared.
    task("shared-mine-p1", due: 1, priority: 1, project: "shared", assignee: me),
    task("shared-alex-today-p1", due: 0, priority: 1, labels: ["errand"], project: "shared", assignee: alex),
    task("shared-open", due: 4, project: "shared"),
    task("shared-open-done", project: "shared", completed: true),
    task("viewed-open", due: 2, project: "viewed"),
    // The other workspace.
    task("client-overdue-p2", due: -1, priority: 2, labels: ["invoice"], project: "client"),
]

private func makeFiltersRepository(workspaces: [Workspace] = [], team: Team = team) -> FixtureRepository {
    FixtureRepository(
        projects: projects, tasks: sample, labels: labels, calendar: Fixtures.referenceCalendar, now: { now },
        workspaces: workspaces, team: team)
}

/// A window with Filters & Labels on screen. Cancel `run` at the end of the test.
@MainActor
private func makeScreen(
    _ repository: any Repository
) -> (lists: TaskLists, model: FiltersAndLabelsModel, run: Task<Void, Never>) {
    let lists = TaskLists(
        repository: repository, toastDuration: .seconds(60), now: { now }, calendar: Fixtures.referenceCalendar)
    let model = lists.filtersAndLabelsModel(calendar: Fixtures.referenceCalendar)
    let run = Task {
        await withDiscardingTaskGroup { group in
            group.addTask { await lists.run() }
            group.addTask { await model.run() }
        }
    }
    return (lists, model, run)
}

@MainActor
private func ids(_ model: FiltersAndLabelsModel, _ filter: TaskFilter) -> [TaskID] {
    model.tasks(in: filter).map(\.id)
}

@Suite("Filters & Labels")
@MainActor
struct FiltersAndLabelsModelTests {
    @Test("Overdue and Due today follow Today, without tasks that have only started")
    func dayFilters() async {
        let (_, model, run) = makeScreen(makeFiltersRepository())
        defer { run.cancel() }
        // The client project counts too: one workspace shows everything.
        #expect(
            await eventually {
                Set(ids(model, .overdue)) == ["home-overdue", "home-deadline-passed", "client-overdue-p2"]
            })
        #expect(await eventually { Set(ids(model, .dueToday)) == ["home-today-p2", "home-deadline-today"] })
        #expect(await eventually { model.count(of: .overdue) == 3 && model.count(of: .dueToday) == 2 })
    }

    @Test("High priority is levels 1 and 2 from every list, each task once, by level and due date")
    func highPriority() async {
        let (_, model, run) = makeScreen(makeFiltersRepository())
        defer { run.cancel() }
        #expect(
            await eventually {
                ids(model, .highPriority) == [
                    "shared-mine-p1", "home-someday-p1", "inbox-p1", "inbox-work-p1", "client-overdue-p2",
                    "home-today-p2",
                ]
            }, "\(ids(model, .highPriority))")
        #expect(await eventually { model.count(of: .highPriority) == 6 })
    }

    @Test("Archived projects are in no filter and no label count, and leave when they are archived")
    func archived() async {
        let repository = makeFiltersRepository()
        let (_, model, run) = makeScreen(repository)
        defer { run.cancel() }
        #expect(await eventually { model.count(of: .unassigned) == 2 && model.count(of: .highPriority) == 6 })
        for filter in TaskFilter.allCases {
            let projects = Set(model.tasks(in: filter).compactMap(\.projectID))
            #expect(projects.isDisjoint(with: ["attic", "old-shared"]), "\(filter)")
        }
        // inbox-p1, inbox-plain and Alex's task; not the done one nor the two in the attic.
        #expect(await eventually { model.count(of: "errand") == 3 })

        await repository.setArchived(true, of: "home")
        #expect(await eventually { !ids(model, .highPriority).contains("home-someday-p1") })
        #expect(await eventually { ids(model, .dueToday).isEmpty && ids(model, .overdue) == ["client-overdue-p2"] })
        await repository.setArchived(false, of: "attic")
        #expect(await eventually { ids(model, .highPriority).contains("attic-overdue-p1") })
        #expect(await eventually { model.count(of: "errand") == 5 })
    }

    @Test("Unassigned lists open tasks of shared projects only, and needs one that is not archived")
    func unassigned() async {
        let (_, model, run) = makeScreen(makeFiltersRepository())
        defer { run.cancel() }
        #expect(await eventually { ids(model, .unassigned) == ["viewed-open", "shared-open"] })
        #expect(model.filters == TaskFilter.allCases)

        let archivedOnly = Team(me: me, memberships: team.memberships.filter { $0.projectID == "old-shared" })
        for other in [Team.none, archivedOnly] {
            let (_, alone, aloneRun) = makeScreen(makeFiltersRepository(team: other))
            defer { aloneRun.cancel() }
            #expect(await eventually { alone.count(of: .highPriority) != nil })
            #expect(alone.filters == [.overdue, .dueToday, .highPriority])
            #expect(alone.tasks(in: .unassigned).isEmpty)
        }
    }

    @Test("Tasks assigned to others follow the switch Today has; a label lists them either way")
    func othersTasks() async {
        let (lists, model, run) = makeScreen(makeFiltersRepository())
        defer { run.cancel() }
        #expect(await eventually { model.count(of: .highPriority) == 6 && lists.team.offersOthersTasksSwitch })
        #expect(!ids(model, .dueToday).contains("shared-alex-today-p1"))
        #expect(model.hidesOthersTasks(in: .highPriority) && !model.hidesOthersTasks(in: .unassigned))
        #expect(await eventually { model.count(of: "errand") == 3 })

        await lists.team.setShowsOthersTasks(true).value
        #expect(await eventually { ids(model, .dueToday).contains("shared-alex-today-p1") })
        #expect(await eventually { ids(model, .highPriority).contains("shared-alex-today-p1") })
        #expect(!model.hidesOthersTasks(in: .highPriority))
        #expect(model.count(of: "errand") == 3)
    }

    @Test("Filters, labels and counts are the chosen workspace's, and change with it")
    func workspaceBoundary() async {
        let scoped = WorkspaceScopedRepository(
            base: makeFiltersRepository(workspaces: [personal, work]),
            selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        let (lists, model, run) = makeScreen(scoped)
        defer { run.cancel() }
        #expect(await eventually { model.labels.map(\.id) == ["errand", "cafe"] })
        #expect(await eventually { Set(ids(model, .overdue)) == ["home-overdue", "home-deadline-passed"] })
        #expect(
            await eventually {
                ids(model, .highPriority) == ["shared-mine-p1", "home-someday-p1", "inbox-p1", "home-today-p2"]
            }, "\(ids(model, .highPriority))")

        #expect(await eventually { lists.workspaces.isVisible })
        #expect(lists.workspaces.choose("ws-work"))
        #expect(await eventually { model.labels.map(\.id) == ["invoice"] })
        #expect(await eventually { model.count(of: "invoice") == 2 })
        #expect(await eventually { ids(model, .overdue) == ["client-overdue-p2"] })
        #expect(await eventually { ids(model, .highPriority) == ["inbox-work-p1", "client-overdue-p2"] })
        #expect(await eventually { model.filters == [.overdue, .dueToday, .highPriority] }, "Nothing is shared there")
        #expect(model.count(of: "errand") == nil, "The other workspace's label is gone")
    }

    @Test("Two accounts with the same IDs keep their own tasks and counts")
    func ownerBoundary() async {
        let other = FixtureRepository(
            projects: [Project(id: "home", name: "Other home")],
            tasks: [task("theirs", priority: 1, labels: ["errand"], project: "home")],
            labels: [TaskLabel(id: "errand", name: "Other errand")], calendar: Fixtures.referenceCalendar,
            now: { now })
        let (_, mine, mineRun) = makeScreen(makeFiltersRepository())
        let (_, theirs, theirRun) = makeScreen(other)
        defer {
            mineRun.cancel()
            theirRun.cancel()
        }
        #expect(await eventually { theirs.count(of: "errand") == 1 && mine.count(of: "errand") == 3 })
        #expect(await eventually { ids(theirs, .highPriority) == ["theirs"] && mine.count(of: .highPriority) == 6 })
        #expect(!ids(mine, .highPriority).contains("theirs"))
    }

    @Test("Completing takes a task out of its filter and label; a viewer's task stays")
    func completing() async throws {
        let repository = makeFiltersRepository()
        let (lists, model, run) = makeScreen(repository)
        defer { run.cancel() }
        #expect(await eventually { model.count(of: .unassigned) == 2 && model.count(of: "errand") == 3 })
        let viewed = try #require(model.tasks(in: .unassigned).first { $0.id == "viewed-open" })
        #expect(lists.team.isReadOnly(viewed))
        await model.toggleCompletion(of: viewed)
        #expect(await repository.taskSnapshot("viewed-open")?.isCompleted == false)

        #expect(await eventually { ids(model, .highPriority).contains("inbox-p1") })
        let inbox = try #require(model.tasks(in: .highPriority).first { $0.id == "inbox-p1" })
        await model.toggleCompletion(of: inbox)
        #expect(await eventually { !ids(model, .highPriority).contains("inbox-p1") })
        #expect(await eventually { model.count(of: "errand") == 2 })
    }

    @Test("Offline keeps the local content; a filter without tasks is empty, the overview never is")
    func offlineAndEmpty() async {
        let repository = makeFiltersRepository()
        await repository.setOffline(true)
        let (lists, model, run) = makeScreen(repository)
        defer { run.cancel() }
        #expect(model.phase == .loading && model.count(of: .overdue) == nil)
        #expect(await eventually { lists.status.isOffline && model.phase == .content })
        #expect(await eventually { model.phase(of: .overdue) == .content && model.count(of: .overdue) == 3 })

        let (_, blank, blankRun) = makeScreen(
            FixtureRepository(calendar: Fixtures.referenceCalendar, now: { now }))
        defer { blankRun.cancel() }
        #expect(await eventually { blank.phase == .content && blank.labels.isEmpty })
        #expect(await eventually { blank.phase(of: .highPriority) == .empty && blank.count(of: .highPriority) == 0 })
    }

    @Test("The model stops with its screen and starts again with current data")
    func restarts() async {
        let repository = makeFiltersRepository()
        let lists = TaskLists(repository: repository, now: { now }, calendar: Fixtures.referenceCalendar)
        let model = lists.filtersAndLabelsModel(calendar: Fixtures.referenceCalendar)
        let window = Task { await lists.run() }
        defer { window.cancel() }
        let shown = Task { await model.run() }
        #expect(await eventually { model.count(of: .highPriority) == 6 })
        shown.cancel()
        await shown.value
        await repository.setArchived(true, of: "home")
        let again = Task { await model.run() }
        defer { again.cancel() }
        #expect(await eventually { !ids(model, .highPriority).contains("home-someday-p1") })
        #expect(await eventually { model.count(of: .highPriority) == 4 })
    }
}
