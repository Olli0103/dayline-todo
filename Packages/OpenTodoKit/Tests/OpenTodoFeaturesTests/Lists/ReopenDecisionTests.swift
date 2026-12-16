import Foundation
import Testing
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let home = ProjectID("home")
private let editable = ProjectID("editable")
private let viewed = ProjectID("viewed")
private let old = ProjectID("old")

/// A task completed `minutes` before the reference date: the fewer, the higher in the list.
private func done(_ id: TaskID, _ project: ProjectID?, minutes: Double = 1) -> TaskItem {
    TaskItem(
        id: id, title: id.rawValue, completedAt: Fixtures.referenceDate.addingTimeInterval(-60 * minutes),
        projectID: project, createdAt: Date(timeIntervalSince1970: 0))
}

/// One completed task in each kind of project, and three in `home`.
private let tasks = [
    done("first", home, minutes: 1), done("second", home, minutes: 2), done("third", home, minutes: 3),
    done("in-editable", editable, minutes: 4), done("in-viewed", viewed, minutes: 5),
    done("in-old", old, minutes: 6), done("in-inbox", nil, minutes: 7),
]

private func makeHistoryRepository() -> FixtureRepository {
    FixtureRepository(
        projects: [
            Project(id: home, name: "Home", position: 1), Project(id: editable, name: "Editable", position: 2),
            Project(id: viewed, name: "Viewed", position: 3),
            Project(id: old, name: "Old", position: 4, isArchived: true),
        ],
        tasks: tasks, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate },
        team: Team(
            me: "me",
            memberships: [
                ProjectMembership(projectID: editable, role: .editor), ProjectMembership(projectID: viewed, role: .viewer),
            ]))
}

/// A window that has not heard of roles or archived projects, as when access changes
/// between the moment a row is drawn and the moment it is used: nothing is observed.
@MainActor
private func makeStaleLists(_ repository: any Repository) -> TaskLists {
    TaskLists(
        repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
        calendar: Fixtures.referenceCalendar)
}

private func task(_ id: TaskID) -> TaskItem { tasks.first { $0.id == id }! }

/// Who may reopen a completed task, in the row and again when the write happens.
@Suite("Reopen decision")
@MainActor
struct ReopenDecisionTests {
    // MARK: - The rule

    @Test(
        "Writable projects and the Inbox allow reopening; viewed and archived ones do not",
        arguments: [
            ("first", .allowed), ("in-editable", .allowed), ("in-inbox", .allowed), ("in-viewed", .readOnly),
            ("in-old", .readOnly),
        ] as [(TaskID, ReopenDecision)])
    func rows(id: TaskID, expected: ReopenDecision) async {
        let (lists, run) = makeLists(makeHistoryRepository())
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded && lists.team.team.sharesProjects })
        #expect(lists.team.reopenDecision(for: task(id)) == expected)
    }

    @Test("A membership without a role is read-only; open and deleted tasks have nothing to reopen")
    func edges() {
        let unknownRole = Team(me: "me", memberships: [ProjectMembership(projectID: home, role: nil)])
        #expect(ReopenDecision(for: task("first"), in: unknownRole) == .readOnly)

        var open = task("first")
        open.completedAt = nil
        #expect(ReopenDecision(for: open, in: .none) == .notCompleted)
        var deleted = task("first")
        deleted.deletedAt = Fixtures.referenceDate
        #expect(ReopenDecision(for: deleted, in: .none) == .notCompleted)
    }

    @Test("Only a write this client does not make is explained under the row")
    func explanation() {
        #expect(ReopenDecision.unsupported(.recurringCompletion).explanation == .recurringCompletion)
        #expect(ReopenDecision.readOnly.explanation == nil)
        #expect(ReopenDecision.allowed.explanation == nil)
    }

    // MARK: - The write

    @Test(
        "Both histories reopen a task the user may write, with Undo",
        arguments: [("first", .all), ("first", .project(home)), ("in-editable", .project(editable))]
            as [(TaskID, CompletedScope)])
    func writable(id: TaskID, scope: CompletedScope) async {
        let repository = makeHistoryRepository()
        let model = makeStaleLists(repository).completedModel(scope)
        #expect(await model.reopen(task(id)))
        #expect(await repository.task(id)?.isCompleted == false)
        #expect(model.undo.toast?.action == .reopened(title: id.rawValue))
        #expect(model.undo.failure == nil)
    }

    @Test(
        "A row that still looks writable writes nothing in a viewed or an archived project, and the failure says why",
        arguments: [("in-viewed", .all), ("in-viewed", .project(viewed)), ("in-old", .all), ("in-old", .project(old))]
            as [(TaskID, CompletedScope)])
    func refused(id: TaskID, scope: CompletedScope) async {
        let repository = makeHistoryRepository()
        let lists = makeStaleLists(repository)
        #expect(lists.team.reopenDecision(for: task(id)).isAllowed, "The window does not know yet")
        let model = lists.completedModel(scope)
        #expect(await !model.reopen(task(id)))
        #expect(await repository.task(id) == task(id), "Nothing was written")
        #expect(lists.undo.toast == nil)
        #expect(lists.undo.failure?.reason == .unsupported(.readOnlyProject))
        #expect(lists.undo.failure?.canRetry == false)
    }

    enum Loss: CaseIterable { case role, archive, deletion }

    @Test("Losing access while the row is visible prevents the write", arguments: Loss.allCases)
    func revoked(_ loss: Loss) async throws {
        let repository = makeHistoryRepository()
        let lists = makeStaleLists(repository)
        let model = lists.completedModel(.project(editable))
        let row = task("in-editable")
        #expect(lists.team.reopenDecision(for: row).isAllowed)
        let reason: WriteFailure.Reason
        switch loss {
        case .role:
            await repository.setProjectRights([editable: ProjectRights(role: "viewer", isShared: true)])
            reason = .unsupported(.readOnlyProject)
        case .archive:
            await repository.setArchived(true, of: editable)
            reason = .unsupported(.readOnlyProject)
        case .deletion:
            // Leaving a shared project takes its tasks from the local copy.
            try await repository.perform(Command.delete(row, at: Fixtures.referenceDate))
            await repository.setTeam(Team(me: "me"))
            reason = .conflict
        }
        #expect(await !model.reopen(row))
        #expect(await repository.task(row.id)?.completedAt == row.completedAt)
        #expect(lists.undo.toast == nil)
        #expect(lists.undo.failure?.reason == reason)
    }

    @Test("Access that came back is used at once, whatever the row showed")
    func restored() async {
        let repository = makeHistoryRepository()
        await repository.setArchived(false, of: old)
        let model = makeStaleLists(repository).completedModel()
        #expect(await model.reopen(task("in-old")))
        #expect(await repository.task("in-old")?.isCompleted == false)
    }

    @Test("An archived project of another workspace is found although the window's lists leave it out")
    func otherWorkspace() async {
        let base = FixtureRepository(
            projects: [Project(id: old, name: "Old", position: 1, workspaceID: "ws-other", isArchived: true)],
            tasks: [task("in-old")], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate },
            workspaces: [
                Workspace(id: "ws-main", name: "Main", isDefault: true),
                Workspace(id: "ws-other", name: "Other"),
            ])
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        let model = makeStaleLists(scoped).completedModel()
        #expect(await !model.reopen(task("in-old")))
        #expect(await base.task("in-old")?.isCompleted == true)
    }

    @Test("Reopening several tasks decides for each one: the writable one is stored, the archived one is not")
    func bulk() async {
        let repository = makeHistoryRepository()
        let lists = makeStaleLists(repository)
        let outcome = await lists.reopenAll([task("first"), task("in-old")])
        #expect(outcome == BulkOutcome(changed: 1, failed: 1))
        #expect(await repository.task("first")?.isCompleted == false)
        #expect(await repository.task("in-old")?.isCompleted == true)
        #expect(lists.undo.failure?.reason == .unsupported(.readOnlyProject))
    }

    @Test("Retry decides again: a project archived after the failure keeps its task completed")
    func retry() async {
        let repository = makeHistoryRepository()
        let lists = makeStaleLists(repository)
        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await !lists.completedModel().reopen(task("first")))
        #expect(lists.undo.failure?.canRetry == true)

        await repository.setArchived(true, of: home)
        await lists.undo.retry()
        #expect(await repository.task("first")?.isCompleted == true)
        #expect(lists.undo.failure?.reason == .unsupported(.readOnlyProject))
    }

    // MARK: - Focus

    /// The history's rows as its list shows them.
    private func rows(_ model: CompletedModel) -> [String] { model.tasks.map(\.id.rawValue) }

    @Test(
        "After a reopening the focus goes to the completed row below, or above for the last one, and stays there",
        arguments: [("first", "second"), ("second", "third"), ("third", "second")] as [(TaskID, TaskID)])
    func focusMovesOn(id: TaskID, next: TaskID) async {
        let model = makeStaleLists(makeHistoryRepository()).completedModel(.project(home))
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.tasks.count == 3 })
        let before = rows(model)
        let focus = RowFocusModel(now: { Fixtures.referenceDate })

        #expect(await model.reopen(task(id), focus: focus))
        #expect(focus.request?.taskID == next)
        #expect(await eventually { model.tasks.count == 2 })
        var history = RowFocusHistory()
        // The project shows the reopened task among its open ones: the focus stays below.
        let after = [id.rawValue] + rows(model)
        history.rowsChanged(from: before, to: after)
        #expect(focus.row(history: history, rows: after) == next.rawValue)
        #expect(focus.row(history: history, rows: after) == nil, "Answered once")
    }

    @Test("The only completed task of a project is followed to its open row")
    func focusOfTheOnlyRow() async {
        let model = makeStaleLists(makeHistoryRepository()).completedModel(.project(editable))
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.tasks.count == 1 })
        let focus = RowFocusModel(now: { Fixtures.referenceDate })
        #expect(await model.reopen(task("in-editable"), focus: focus))
        #expect(focus.row(history: RowFocusHistory(), rows: ["in-editable"]) == "in-editable")
    }

    @Test("A refused reopening leaves the focus where it is")
    func focusAfterRefusal() async {
        let model = makeStaleLists(makeHistoryRepository()).completedModel()
        let focus = RowFocusModel(now: { Fixtures.referenceDate })
        #expect(await !model.reopen(task("in-old"), focus: focus))
        #expect(focus.request == nil)
    }

    @Test("Back from the detail returns to the completed row, or to its neighbour when it was reopened there")
    func focusAfterBack() async throws {
        let repository = makeHistoryRepository()
        let lists = makeStaleLists(repository)
        let model = lists.completedModel()
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        // Archived tasks appear in their own project history only.
        let visible = tasks.filter { $0.projectID != old }.map(\.id)
        try #require(await eventually { model.tasks.map(\.id) == visible })
        var open = NavigationState(selection: .projects)
        open.setPath([.completed, .task("second")], for: .projects)
        var closed = open
        closed.setPath([.completed], for: .projects)
        let focus = RowFocusModel(now: { Fixtures.referenceDate })
        focus.restore(try #require(closed.closedTask(since: open)))
        var history = RowFocusHistory()
        let before = rows(model)
        #expect(focus.row(history: history, rows: before) == "second")

        // Reopened in the detail: the list hears of it a moment after Back.
        #expect(await lists.undo.toggleCompletion(of: task("second"), playsFeedback: false))
        try #require(await eventually { model.tasks.map(\.id) == visible.filter { $0 != "second" } })
        history.rowsChanged(from: before, to: rows(model))
        #expect(focus.row(history: history, rows: rows(model)) == "third")
    }
}
