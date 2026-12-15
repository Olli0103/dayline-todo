import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let robin = Fixtures.teamUser
private let alex = Fixtures.teamMemberAlex

private func event(
    _ id: String, _ kind: ActivityKind = .completed, by actor: ActivityActor = .account(robin), name: String? = nil,
    daysAgo: Double = 0, task: TaskID? = "t1", project: ProjectID? = nil
) -> ActivityEvent {
    ActivityEvent(
        id: id, kind: kind, actor: actor, actorName: name, entity: "task", entityID: id, taskID: task,
        projectID: project,
        date: now.addingTimeInterval(-daysAgo * 86_400))
}

/// A scripted activity source that records what it was asked.
private final class Source: ActivityReporting {
    struct Call: Equatable {
        var workspace: WorkspaceID?
        var query: ActivityQuery
        var cursor: String?
    }

    typealias Answer = @Sendable (Call) async throws -> ActivityPage

    private let state: Mutex<(calls: [Call], deviceCalls: Int, answer: Answer)>
    private let device: [ActivityEvent]

    init(device: [ActivityEvent] = [], answer: @escaping Answer) {
        self.device = device
        state = Mutex((calls: [], deviceCalls: 0, answer: answer))
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var deviceCalls: Int { state.withLock { $0.deviceCalls } }

    func answer(_ answer: @escaping Answer) { state.withLock { $0.answer = answer } }

    func activity(
        _ query: ActivityQuery, in workspace: WorkspaceID?, after cursor: ActivityCursor?
    ) async throws -> ActivityPage {
        let call = Call(workspace: workspace, query: query, cursor: cursor?.value)
        let answer = state.withLock { state in
            state.calls.append(call)
            return state.answer
        }
        return try await answer(call)
    }

    func deviceActivity(_ query: ActivityQuery, in workspace: WorkspaceID?) async throws -> [ActivityEvent] {
        state.withLock { $0.deviceCalls += 1 }
        return device.filter(query.matches)
    }
}

private func page(_ events: [ActivityEvent], next: String? = nil) -> ActivityPage {
    ActivityPage(events: events, next: next.map { ActivityCursor(workspaceID: "ws", value: $0) })
}

@Suite("Reporting model")
@MainActor
struct ReportingModelTests {
    /// A window on the team sample whose people are known, with a scripted source.
    private func makeModel(
        _ source: Source, repository: (any Repository)? = nil
    ) async -> (ReportingModel, TaskLists, Task<Void, Never>) {
        let sample = Fixtures.teamSample()
        let repository =
            repository
            ?? FixtureRepository(
                projects: sample.data.projects, tasks: sample.data.tasks, calendar: Fixtures.referenceCalendar,
                now: { now }, team: sample.team)
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { now }, calendar: Fixtures.referenceCalendar)
        let run = Task { await lists.run() }
        _ = await eventually { lists.team.team.me != nil && lists.projects.hasLoaded && lists.status.status != nil }
        let model = ReportingModel(
            repository: repository, source: source, workspaces: lists.workspaces, projects: lists.projects,
            team: lists.team, status: lists.status, now: { now }, calendar: Fixtures.referenceCalendar)
        return (model, lists, run)
    }

    @Test("The server's changes by day, with the user's and the team's sums")
    func server() async {
        let source = Source { _ in
            page([
                event("a"), event("b", by: .account(alex), name: "Alex", daysAgo: 1), event("c", by: .automation),
            ])
        }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        #expect(!model.hasLoaded)
        await model.reload()
        #expect(model.hasLoaded && model.limitation == nil && !model.hasMore)
        #expect(model.days.map(\.day) == [model.today, model.today.adding(days: -1)])
        #expect(model.summary.mine.completed == 1 && model.summary.others.completed == 1)
        #expect(model.summary.unattributed.completed == 1)
        #expect(source.deviceCalls == 0)
    }

    @Test("Periods are whole account days; a custom one works in either order")
    func periods() async throws {
        let (model, _, run) = await makeModel(Source { _ in page([]) })
        defer { run.cancel() }
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(now, in: calendar)
        #expect(model.query.from == today.adding(days: -6).start(in: calendar))
        #expect(model.query.until == today.adding(days: 1).start(in: calendar))
        model.period = .custom(today, today.adding(days: -2))
        #expect(model.query.from == today.adding(days: -2).start(in: calendar))
        #expect(model.query.until == today.adding(days: 1).start(in: calendar))
    }

    @Test("Every filter needs a new answer and goes into the query")
    func filters() async {
        let source = Source { _ in page([]) }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        let start = model.loadKey
        model.person = .me
        #expect(model.loadKey != start)
        model.project = .inbox
        model.categories = [.time]
        await model.reload()
        #expect(source.calls.last?.query.actor == robin)
        #expect(source.calls.last?.query.project == .inbox)
        #expect(source.calls.last?.query.categories == [.time])
        model.person = .member(alex)
        #expect(model.query.actor == alex)
    }

    @Test("Team is every other account, without the changes nobody is recorded for")
    func teamFilter() async {
        let source = Source { _ in
            page([
                event("mine"), event("alex", by: .account(alex)), event("link", by: .publicLink),
                event("?", by: .unknown),
            ])
        }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        await model.reload()
        model.person = .team
        #expect(model.visibleEvents.map(\.id) == ["alex"])
        #expect(model.query.actor == nil, "the server has no filter for it")
        model.person = .me
        #expect(model.visibleEvents.map(\.id) == ["mine"])
    }

    @Test("Names: you, the server's name, the member's, or someone else")
    func names() async {
        let (model, _, run) = await makeModel(Source { _ in page([]) })
        defer { run.cancel() }
        #expect(model.actor(of: event("1", name: "Robin")) == .you)
        #expect(model.actor(of: event("2", by: .account("gone"), name: "Kim")) == .member("Kim"))
        #expect(model.actor(of: event("3", by: .account(alex))) == .member("Alex"))
        #expect(model.actor(of: event("4", by: .account("gone"))) == .someoneElse)
        #expect(model.actor(of: event("5", by: .unknown)) == .notRecorded)
        #expect(model.actor(of: event("6", by: .publicLink, name: "Robin")) == .publicLink)
    }

    @Test("Pages load by themselves up to the limit, older ones on demand, none twice")
    func paging() async {
        let source = Source { call in
            let index = Int(call.cursor ?? "0") ?? 0
            // Each page repeats the last event of the one before.
            return page([event("\(index)"), event("\(index + 1)")], next: index < 6 ? "\(index + 1)" : nil)
        }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        await model.reload()
        #expect(source.calls.count == ReportingModel.automaticPages)
        #expect(model.hasMore)
        #expect(Set(model.visibleEvents.map(\.id)).count == model.visibleEvents.count)
        await model.loadOlder()
        #expect(source.calls.count == 7 && !model.hasMore)
        #expect(model.visibleEvents.count == 8)
        await model.loadOlder()
        #expect(source.calls.count == 7)
    }

    @Test("A failed older page keeps what is loaded and can be asked for again")
    func olderFails() async {
        let source = Source { call in
            if call.cursor != nil { throw ActivityReportError.connection(.offline) }
            return page([event("a")], next: "1")
        }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        await model.reload()
        #expect(model.olderFailed && model.hasMore && model.visibleEvents.map(\.id) == ["a"])
        #expect(model.limitation == nil)
        source.answer { _ in page([event("b")]) }
        await model.loadOlder()
        #expect(!model.olderFailed && !model.hasMore && model.visibleEvents.map(\.id) == ["a", "b"])
    }

    @Test(
        "Without the server the device's facts show, with the reason",
        arguments: [
            (ActivityReportError.noServer, ReportingLimitation.noServer), (.unavailable, .unavailable),
            (.connection(.offline), .offline), (.connection(.expired), .signInNeeded),
            (.connection(.insufficientScope), .signInNeeded), (.connection(.server(statusCode: 500)), .unreachable),
        ])
    func fallback(error: ActivityReportError, limitation: ReportingLimitation) async {
        let source = Source(device: [event("device")]) { _ in throw error }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        await model.reload()
        #expect(model.limitation == limitation && !model.showsEarlierAnswer)
        #expect(model.visibleEvents.map(\.id) == ["device"] && !model.hasMore)
    }

    @Test("An earlier answer for the same filters stays while the server is away, for other filters it does not")
    func earlierAnswer() async {
        let source = Source(device: [event("device")]) { _ in page([event("server")]) }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        await model.reload()
        source.answer { _ in throw ActivityReportError.connection(.offline) }
        await model.reload()
        #expect(model.limitation == .offline && model.showsEarlierAnswer)
        #expect(model.visibleEvents.map(\.id) == ["server"])
        model.period = .today
        await model.reload()
        #expect(model.limitation == .offline && !model.showsEarlierAnswer)
        #expect(model.visibleEvents.map(\.id) == ["device"])
        source.answer { _ in page([event("server")]) }
        await model.reload()
        #expect(model.limitation == nil && model.visibleEvents.map(\.id) == ["server"])
    }

    @Test("While the app is offline the server is asked only on request")
    func offline() async {
        let repository = FixtureRepository(
            calendar: Fixtures.referenceCalendar, now: { now }, team: Fixtures.teamSample().team)
        let source = Source(device: [event("device")]) { _ in page([event("server")]) }
        let (model, lists, run) = await makeModel(source, repository: repository)
        defer { run.cancel() }
        let online = model.loadKey
        await repository.setOffline(true)
        #expect(await eventually { lists.status.isOffline })
        #expect(model.loadKey != online)
        await model.reload()
        #expect(source.calls.isEmpty && model.limitation == .offline)
        await model.reload(asksServer: true)
        #expect(source.calls.count == 1 && model.limitation == nil)
    }

    @Test("The answer to an older question never replaces a newer one")
    func overtaken() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (asked, ask) = AsyncStream.makeStream(of: Void.self)
        let source = Source { _ in
            ask.yield()
            for await _ in gate { break }
            return page([event("old")])
        }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        let first = Task { await model.reload() }
        for await _ in asked { break }
        source.answer { _ in page([event("new")]) }
        await model.reload()
        open.yield()
        await first.value
        #expect(model.visibleEvents.map(\.id) == ["new"] && !model.isLoading)
    }

    @Test("Choosing another workspace hides the old one's changes at once and drops its project filter")
    func workspaceSwitch() async {
        let base = FixtureRepository(
            projects: [
                Project(id: "garden", name: "Garden", position: 1),
                Project(id: "site", name: "Website", position: 2, workspaceID: "ws-work"),
            ],
            calendar: Fixtures.referenceCalendar, now: { now },
            workspaces: [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true), Workspace(id: "ws-work", name: "Work"),
            ], team: Team(me: robin))
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        let source = Source { call in
            page([event(call.workspace?.rawValue ?? "none", project: call.workspace == "ws-work" ? "site" : "garden")])
        }
        let (model, lists, run) = await makeModel(source, repository: scoped)
        defer { run.cancel() }
        #expect(await eventually { lists.workspaces.current == "ws-personal" })
        model.project = .project("garden")
        await model.reload()
        #expect(model.visibleEvents.map(\.id) == ["ws-personal"])

        lists.workspaces.choose("ws-work")
        #expect(model.visibleEvents.isEmpty, "before anything is loaded")
        await model.reload()
        #expect(model.project == .all)
        #expect(source.calls.last?.workspace == "ws-work")
        #expect(model.visibleEvents.map(\.id) == ["ws-work"])
    }

    @Test("The scoped repository reads the chosen workspace, also before the window knows it")
    func scopedRepository() async throws {
        let base = FixtureRepository(
            tasks: [
                TaskItem(id: "home", title: "Home", createdAt: now),
                TaskItem(id: "work", title: "Work", workspaceID: "ws-work", createdAt: now),
            ],
            calendar: Fixtures.referenceCalendar, now: { now },
            workspaces: [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true), Workspace(id: "ws-work", name: "Work"),
            ])
        let scoped = WorkspaceScopedRepository(
            base: base,
            selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        #expect(try await scoped.deviceActivity(ActivityQuery(), in: nil).map(\.taskID) == ["work"])
        #expect(try await scoped.deviceActivity(ActivityQuery(), in: "ws-personal").map(\.taskID) == ["home"])
    }

    @Test("A row opens its task only while the device holds it")
    func opening() async {
        let (model, _, run) = await makeModel(Source { _ in page([]) })
        defer { run.cancel() }
        #expect(await model.taskToOpen(for: event("1", task: T.buyMilk.en)) == T.buyMilk.en)
        #expect(await model.taskToOpen(for: event("2", task: "gone")) == nil)
        #expect(await model.taskToOpen(for: event("3", task: nil)) == nil)
    }

    @Test("The person filter lists the members of the projects shown and who the changes name, not the user")
    func members() async {
        let source = Source { _ in page([event("a", by: .account("left"), name: "Kim"), event("b", name: "Robin")]) }
        let (model, _, run) = await makeModel(source)
        defer { run.cancel() }
        #expect(model.memberChoices.map(\.name) == ["Alex", "Sam"])
        await model.reload()
        #expect(model.memberChoices.map(\.name) == ["Alex", "Kim", "Sam"])
    }
}
