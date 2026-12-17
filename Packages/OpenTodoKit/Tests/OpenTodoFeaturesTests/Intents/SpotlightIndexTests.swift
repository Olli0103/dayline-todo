import Foundation
import Synchronization
import OpenTodoCredentials
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate

/// Every sample task except the completed ones (`waterPlants`, and those of the Completed
/// list, issue #89) and those no list shows: the
/// one parked in Someday without a project (`potteryCourse`), and the two planned only by a
/// time sector without a project, due date or deadline (`clearGarage`, `chooseWallpaper`:
/// a sector takes a task out of the Inbox, and Today and Upcoming don't read it, WP-27c).
/// `taxReturn` has a sector too, but its deadline lists it in Upcoming.
private let listedSampleTasks: Set<TaskID> = Set(
    T.allCases.filter {
        ![.waterPlants, .potteryCourse, .clearGarage, .chooseWallpaper,
          .bookFlights, .fixBikeLight, .weeklyReview, .waterVegetables, .cleanGutters].contains($0)
    }.map(\.en))

/// Records what the indexer asks of the system index.
private final class FakeIndex: SpotlightTaskIndex {
    enum Call: Hashable {
        case index([TaskID])
        case remove([TaskID])
        case removeAll
    }

    private let state = Mutex<(items: [TaskID: TaskSummary], calls: [Call], failsNext: Bool)>(([:], [], false))

    var items: [TaskID: TaskSummary] { state.withLock { $0.items } }
    var calls: [Call] { state.withLock { $0.calls } }

    func failNextCall() { state.withLock { $0.failsNext = true } }

    func index(_ items: [TaskSummary]) async throws {
        try state.withLock { state in
            state.calls.append(.index(items.map(\.id)))
            if state.failsNext {
                state.failsNext = false
                throw AppError.timeout()
            }
            for item in items { state.items[item.id] = item }
        }
        // Like Core Spotlight, return a moment after the change shows: a test that reads
        // `indexed` right after seeing the items must wait for it (the macOS CI failure).
        try? await Task.sleep(for: .milliseconds(10))
    }

    func remove(_ ids: [TaskID]) async throws {
        try state.withLock { state in
            state.calls.append(.remove(ids))
            if state.failsNext {
                state.failsNext = false
                throw AppError.timeout()
            }
            for id in ids { state.items[id] = nil }
        }
    }

    func removeAll() async throws {
        try state.withLock { state in
            state.calls.append(.removeAll)
            if state.failsNext {
                state.failsNext = false
                throw AppError.timeout()
            }
            state.items = [:]
        }
    }
}

/// `base`, with a project list the test sets (`setProjects`) instead of the base's.
private final class ScriptedProjectsRepository: Repository {
    let base: FixtureRepository
    private let projectList: Mutex<(projects: [Project], continuations: [AsyncStream<[Project]>.Continuation])>
    private let extraTasks: [ProjectID: [TaskItem]]

    init(_ base: FixtureRepository, projects: [Project], extraTasks: [ProjectID: [TaskItem]] = [:]) {
        self.base = base
        self.projectList = Mutex((projects, []))
        self.extraTasks = extraTasks
    }

    func setProjects(_ projects: [Project]) {
        let continuations = projectList.withLock { state in
            state.projects = projects
            return state.continuations
        }
        for continuation in continuations { continuation.yield(projects) }
    }

    func projects() -> AsyncStream<[Project]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [Project].self)
        let projects = projectList.withLock { state in
            state.continuations.append(continuation)
            return state.projects
        }
        continuation.yield(projects)
        return stream
    }

    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        if let tasks = extraTasks[id] {
            return AsyncStream { $0.yield(tasks) }
        }
        return base.project(id)
    }

    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

/// Collects a stream's values in the background.
@MainActor
private final class Collector<Element: Sendable> {
    private(set) var values: [Element] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Element>) {
        task = Task { [weak self] in
            for await value in stream { self?.values.append(value) }
        }
    }

    var last: Element? { values.last }

    func cancel() { task?.cancel() }
}

@Suite("All open tasks of the lists, for Spotlight")
@MainActor
struct OpenTaskCatalogTests {
    @Test("One snapshot holds every open task a list shows, each once")
    func everyListedTask() async {
        let repository = makeRepository()
        let collector = Collector(OpenTaskCatalog.snapshots(of: repository))
        defer { collector.cancel() }
        #expect(await eventually { collector.last.map { Set($0.tasks.map(\.id)) } == listedSampleTasks })
        let snapshot = collector.values[0]
        #expect(Set(snapshot.tasks.map(\.id)) == listedSampleTasks, "The first snapshot is already complete")
        #expect(snapshot.tasks.count == listedSampleTasks.count)
        #expect(snapshot.projects == (await repository.projectsSnapshot()))
    }

    @Test("A completed task leaves, a new task joins, a renamed task changes")
    func followsChanges() async throws {
        let repository = makeRepository()
        let collector = Collector(OpenTaskCatalog.snapshots(of: repository))
        defer { collector.cancel() }
        #expect(await eventually { collector.last != nil })

        let slides = try #require(await repository.task(T.prepareSlides.en))
        try await repository.perform(.complete(slides, at: now))
        #expect(await eventually { collector.last?.tasks.contains { $0.id == slides.id } == false })

        try await repository.create(TaskDraft(title: "Fresh", projectID: P.garden.en), taskID: "fresh", at: now)
        #expect(await eventually { collector.last?.tasks.contains { $0.id == "fresh" } == true })

        let milk = try #require(await repository.task(T.buyMilk.en))
        var renamed = milk
        renamed.title = "Buy oat milk"
        try await repository.perform(try #require(Command.update(milk, to: renamed)))
        #expect(await eventually { collector.last?.tasks.first { $0.id == milk.id }?.title == "Buy oat milk" })
    }

    @Test("A new project's tasks join once it has answered; a project that is gone takes its tasks away")
    func projectsComeAndGo() async {
        let base = makeRepository(empty: true)
        let extra = TaskItem(id: "x", title: "In the new project", projectID: "new", createdAt: now)
        let repository = ScriptedProjectsRepository(base, projects: [], extraTasks: ["new": [extra]])
        let collector = Collector(OpenTaskCatalog.snapshots(of: repository))
        defer { collector.cancel() }
        #expect(await eventually { collector.last?.tasks.isEmpty == true })

        repository.setProjects([Project(id: "new", name: "New")])
        #expect(await eventually { collector.last?.tasks.map(\.id) == ["x"] })
        #expect(
            !collector.values.contains { $0.projects.count == 1 && $0.tasks.isEmpty },
            "Never a snapshot with the project but without its tasks")

        repository.setProjects([])
        #expect(await eventually { collector.last?.tasks.isEmpty == true && collector.last?.projects.isEmpty == true })
    }
}

@Suite("What Spotlight holds")
struct SpotlightTaskSetTests {
    @Test("Open tasks with title and project name; never notes")
    func items() {
        let projects = [Project(id: "home", name: "Home")]
        var done = TaskItem(id: "done", title: "Done", createdAt: now)
        done.completedAt = now
        let snapshot = OpenTaskSnapshot(
            tasks: [
                TaskItem(id: "a", title: "Paint", notes: "Secret note", projectID: "home", createdAt: now),
                TaskItem(id: "b", title: "Call", createdAt: now), done,
                TaskItem(id: "c", title: "enc:v1:eHl6", createdAt: now),
            ],
            projects: projects)
        let items = SpotlightTaskSet.items(of: snapshot)
        #expect(
            items == [
                TaskSummary(id: "a", title: "Paint", projectName: "Home"),
                TaskSummary(id: "b", title: "Call"),
            ])
        #expect(!String(describing: items).contains("Secret"))
    }

    @Test("Changes: new and changed items are replaced, missing ones removed, equal ones left alone")
    func changes() {
        let indexed: [TaskID: TaskSummary] = [
            "same": TaskSummary(id: "same", title: "Same"),
            "renamed": TaskSummary(id: "renamed", title: "Old"),
            "moved": TaskSummary(id: "moved", title: "Moved", projectName: "Home"),
            "done": TaskSummary(id: "done", title: "Done"),
        ]
        let changes = SpotlightIndexChanges.from(
            indexed,
            to: [
                TaskSummary(id: "same", title: "Same"), TaskSummary(id: "renamed", title: "New"),
                TaskSummary(id: "moved", title: "Moved", projectName: "Work"), TaskSummary(id: "new", title: "New"),
            ])
        #expect(changes.upserts.map(\.id) == ["moved", "new", "renamed"])
        #expect(changes.removals == ["done"])
        #expect(SpotlightIndexChanges.from(indexed, to: Array(indexed.values)).isEmpty)
    }
}

@Suite("Keeping Spotlight in step with the account")
@MainActor
struct SpotlightTaskIndexerTests {
    private func expectedItems(_ repository: FixtureRepository) async -> [TaskID: TaskSummary] {
        let names = TaskSummary.projectNames(await repository.projectsSnapshot())
        var items: [TaskID: TaskSummary] = [:]
        for task in await repository.allTasks() where listedSampleTasks.contains(task.id) {
            items[task.id] = TaskSummary(task, projectNames: names)
        }
        return items
    }

    @Test("An index entry retains its original owner when two servers share a task ID")
    func staleResult() async throws {
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        let a = RouteOwner.account(AccountID(rawValue: "A"))
        let b = RouteOwner.account(AccountID(rawValue: "B"))
        let repository = makeRepository()
        let ref = TaskRef(T.buyMilk.en, owner: a)
        let key = TaskID(ref.spotlightIdentifier)
        indexer.follow(repository, owner: a)
        #expect(await eventually { index.items[key] != nil })
        indexer.follow(repository, owner: b)
        let replacement = TaskID(TaskRef(ref.value, owner: b).spotlightIdentifier)
        #expect(await eventually { index.items[replacement] != nil && index.items[key] == nil })
        let stale = try #require(TaskRef(spotlightIdentifier: key.rawValue))
        var requests = PendingOpenRequests()
        requests.request(.task(stale.value), owner: stale.owner)
        #expect(requests.take(for: b) == nil)
        #expect(TaskRef(spotlightIdentifier: ref.value.rawValue) == nil)
        let dotted = TaskRef("a.b.c", owner: a)
        #expect(TaskRef(spotlightIdentifier: dotted.spotlightIdentifier) == dotted)
        indexer.follow(nil)
        await indexer.waitUntilIdle()
    }

    @Test("Following an account clears the index, then fills it with its open tasks")
    func fills() async throws {
        let repository = makeRepository()
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        var changes = 0
        indexer.onChange = { changes += 1 }
        indexer.follow(repository)
        let expected = await expectedItems(repository)
        // The indexer records a call once it has returned, one hop after the index changed.
        #expect(await eventually { index.items == expected && indexer.indexed == expected })
        #expect(index.calls.first == .removeAll, "Whatever an earlier launch left is cleared first")
        #expect(index.calls.count == 2, "One call for all tasks")
        #expect(await eventually { changes == 2 }, "Reported after clearing and after filling")

        // A change that leaves the index as it is (a new note) reports nothing.
        let milk = try #require(await repository.task(T.buyMilk.en))
        var noted = milk
        noted.notes = "Oat"
        try await repository.perform(try #require(Command.update(milk, to: noted)))
        #expect(await staysTrue { changes == 2 && index.calls.count == 2 })
    }

    @Test("Completing removes, editing replaces, deleting removes")
    func updates() async throws {
        let repository = makeRepository()
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        indexer.follow(repository)
        #expect(await eventually { index.items.count == listedSampleTasks.count })

        let plumber = try #require(await repository.task(T.callPlumber.en))
        try await repository.perform(.complete(plumber, at: now))
        #expect(await eventually { index.items[plumber.id] == nil })
        #expect(index.calls.last == .remove([plumber.id]))

        let slides = try #require(await repository.task(T.prepareSlides.en))
        let move = try #require(Command.move(slides, toProject: P.home.en))
        try await repository.perform(move)
        let homeName = await repository.projectsSnapshot().first { $0.id == P.home.en }?.name
        #expect(await eventually { index.items[slides.id]?.projectName == homeName })
        #expect(index.calls.last == .index([slides.id]), "Only the changed task is indexed again")

        let milk = try #require(await repository.task(T.buyMilk.en))
        try await repository.perform(.delete(milk))
        #expect(await eventually { index.items[milk.id] == nil })

        try await repository.undo(try await repository.perform(.complete(plumber, at: now)))
        #expect(await eventually { index.items[plumber.id] != nil }, "Reopened tasks come back")
    }

    @Test("Signing out clears the index and nothing comes back")
    func signOut() async throws {
        let repository = makeRepository()
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        indexer.follow(repository)
        #expect(await eventually { !index.items.isEmpty })

        indexer.follow(nil)
        await indexer.waitUntilIdle()
        #expect(index.items.isEmpty)
        #expect(indexer.indexed.isEmpty)
        #expect(index.calls.last == .removeAll)

        // Changes in the closed account reach nothing.
        try await repository.create(TaskDraft(title: "After sign-out"), taskID: "late", at: now)
        #expect(await staysTrue { index.items.isEmpty })
    }

    @Test("A launch on fixture data follows nothing: what an earlier launch indexed is cleared, nothing is added")
    func fixtureLaunch() async throws {
        // An earlier launch (a live account, or a build before issue #185 that indexed the
        // fixtures) left items in the system index.
        let index = FakeIndex()
        let leftover = try #require(
            TaskSummary(TaskItem(id: "earlier", title: "From an earlier launch", createdAt: now), projectNames: [:]))
        try await index.index([leftover])
        #expect(!index.items.isEmpty)

        // AppAccounts hands Spotlight `nil` on fixture data, as at sign-out.
        let indexer = SpotlightTaskIndexer(index: index)
        var changes = 0
        indexer.onChange = { changes += 1 }
        indexer.follow(nil)
        await indexer.waitUntilIdle()
        #expect(index.items.isEmpty)
        #expect(indexer.indexed.isEmpty)
        #expect(index.calls.last == .removeAll)
        #expect(changes == 1, "Siri's task phrases are refreshed once, to none")

        // Following nothing again changes nothing.
        let calls = index.calls
        indexer.follow(nil)
        await indexer.waitUntilIdle()
        #expect(index.calls == calls)
    }

    @Test("Another account replaces the old account's items completely")
    func accountSwitch() async {
        let first = makeRepository()
        let second = FixtureRepository(
            tasks: [TaskItem(id: "other", title: "Other account", createdAt: now)],
            calendar: Fixtures.referenceCalendar, now: { now })
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        indexer.follow(first)
        #expect(await eventually { !index.items.isEmpty })

        // AccountSession reports the old account closing, then the new one.
        indexer.follow(nil)
        indexer.follow(second)
        // The indexer records a call once it has returned, one hop after the index changed.
        #expect(
            await eventually {
                index.items.keys.sorted() == ["other"] && indexer.indexed.keys.sorted() == ["other"]
            })
    }

    @Test("A failed clear is retried before indexing the new account")
    func accountSwitchWaitsForClear() async {
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        indexer.follow(makeRepository())
        #expect(await eventually { !indexer.indexed.isEmpty })
        let priorCalls = index.calls.count
        index.failNextCall()
        let next = FixtureRepository(tasks: [TaskItem(id: "next", title: "Next account", createdAt: now)])
        indexer.follow(next)
        #expect(await eventually { index.calls.count >= priorCalls + 3 })
        #expect(Array(index.calls.dropFirst(priorCalls)) == [.removeAll, .removeAll, .index(["next"])])
        #expect(index.items.keys.sorted() == ["next"])
        indexer.follow(nil)
        await indexer.waitUntilIdle()
    }

    // Security review S06: a purge that failed is never dropped.

    @Test("S06: a purge that fails at sign-out is tried again until the index is empty")
    func signOutRetriesAFailedPurge() async {
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        indexer.follow(makeRepository())
        #expect(await eventually { !indexer.indexed.isEmpty })
        let priorCalls = index.calls.count
        index.failNextCall()
        indexer.follow(nil)
        // No change of the signed-out account will ever come: the indexer retries by itself.
        #expect(await eventually { index.items.isEmpty })
        await indexer.waitUntilIdle()
        #expect(Array(index.calls.dropFirst(priorCalls)) == [.removeAll, .removeAll])
        #expect(indexer.indexed.isEmpty)
    }

    @Test("S06: after a purge that never finished, the next launch purges before anything else, signed out or not")
    func relaunchPurgesFirst() async {
        // Sign-out failed to purge and the app was ended before its retry: at the next
        // launch the old account's items are still in the system's index.
        let leftover = FakeIndex()
        let old = TaskSummary(id: "old", title: "Previous account")
        try? await leftover.index([old])
        #expect(leftover.items.keys.sorted() == ["old"])
        // Signed out at launch: the index is emptied.
        let signedOut = SpotlightTaskIndexer(index: leftover)
        signedOut.follow(nil)
        await signedOut.waitUntilIdle()
        #expect(leftover.items.isEmpty)

        // Another account at launch, with a purge that fails once more: nothing of the new
        // account goes in before the old account's items are out.
        try? await leftover.index([old])
        let priorCalls = leftover.calls.count
        leftover.failNextCall()
        let replaced = SpotlightTaskIndexer(index: leftover)
        let next = FixtureRepository(tasks: [TaskItem(id: "next", title: "Next account", createdAt: now)])
        replaced.follow(next)
        #expect(await eventually { leftover.items.keys.sorted() == ["next"] })
        #expect(Array(leftover.calls.dropFirst(priorCalls)) == [.removeAll, .removeAll, .index(["next"])])
        replaced.follow(nil)
        await replaced.waitUntilIdle()
    }

    @Test("Following the same repository again changes nothing")
    func sameRepository() async {
        let repository = makeRepository()
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        indexer.follow(repository)
        #expect(await eventually { !index.items.isEmpty })
        let calls = index.calls
        indexer.follow(repository)
        #expect(await staysTrue { index.calls == calls })
    }

    @Test("A failed index call is retried with the next change")
    func retries() async throws {
        let repository = makeRepository()
        let index = FakeIndex()
        let indexer = SpotlightTaskIndexer(index: index)
        indexer.follow(repository)
        #expect(await eventually { !index.items.isEmpty })

        index.failNextCall()
        try await repository.create(TaskDraft(title: "First"), taskID: "first", at: now)
        #expect(await eventually { index.calls.last == .index(["first"]) })
        #expect(index.items["first"] == nil)
        try await repository.create(TaskDraft(title: "Second"), taskID: "second", at: now)
        #expect(await eventually { index.items["first"] != nil && index.items["second"] != nil })
    }
}

@Suite("Opening a place from Siri, Shortcuts or Spotlight")
struct OpenRequestTests {
    @Test("Only the latest request waits, and only one window takes it")
    func pending() {
        var requests = PendingOpenRequests()
        #expect(requests.take() == nil)
        requests.request(.today)
        requests.request(.task("t"))
        #expect(requests.count == 2)
        #expect(requests.take() == .task("t"))
        #expect(requests.take() == nil)
    }

    @Test("iPhone: Today and Inbox open at the top of their tab; a task is pushed onto the selected tab once")
    func phone() {
        let state = NavigationState(
            selection: .search, paths: [.today: [.project(P.home.en)], .search: [.label("errands")]])
        let today = state.opening(.today)
        #expect(today.selection == .today)
        #expect(today.path(for: .today).isEmpty)
        #expect(today.path(for: .search) == [.label("errands")], "Other tabs keep their place")

        #expect(state.opening(.inbox).selection == .inbox)

        let task = state.opening(.task("t"))
        #expect(task.selection == .search)
        #expect(task.path(for: .search) == [.label("errands"), .task("t")])
        #expect(task.opening(.task("t")) == task, "Opening the same task again pushes nothing")
    }

    @Test("Mac: a task opens in its project, the Inbox, Today or Upcoming")
    func macHome() {
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(now, in: calendar)
        func home(_ task: TaskItem) -> SidebarItem { .home(of: task, now: now, calendar: calendar) }
        #expect(home(TaskItem(id: "a", title: "A", projectID: "p", createdAt: now)) == .project("p"))
        #expect(home(TaskItem(id: "b", title: "B", createdAt: now)) == .inbox)
        #expect(home(TaskItem(id: "c", title: "C", due: .allDay(today), createdAt: now)) == .today)
        #expect(home(TaskItem(id: "d", title: "D", due: .allDay(today.adding(days: -2)), createdAt: now)) == .today)
        #expect(home(TaskItem(id: "e", title: "E", due: .allDay(today.adding(days: 3)), createdAt: now)) == .upcoming)
    }

    private static let sidebar: [SidebarItem?] = [
        .inbox, .today, .upcoming, .projects, .filters, .reporting, .project("p"), .completed, .trash, .assigned, nil,
    ]

    @Test("Mac: a reminder opens its task's list, whatever the sidebar shows", arguments: sidebar)
    func macReminderDestination(selected: SidebarItem?) {
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(now, in: calendar)
        func destination(_ task: TaskItem) -> SidebarItem {
            .destination(opening: task, from: selected, now: now, calendar: calendar)
        }
        #expect(destination(TaskItem(id: "a", title: "A", projectID: "q", createdAt: now)) == .project("q"))
        #expect(destination(TaskItem(id: "b", title: "B", createdAt: now)) == .inbox)
        #expect(destination(TaskItem(id: "c", title: "C", due: .allDay(today), createdAt: now)) == .today)
        #expect(
            destination(TaskItem(id: "d", title: "D", due: .allDay(today.adding(days: 3)), createdAt: now))
                == .upcoming)
    }

    @Test("Mac: a reminder's missing task is named in the inspector, which is always beside the list",
          arguments: sidebar)
    func macMissingTaskDestination(selected: SidebarItem?) {
        let destination = SidebarItem.destination(
            opening: nil, from: selected, now: now, calendar: Fixtures.referenceCalendar)
        #expect(destination.hasInspector)
        if let selected, selected.hasInspector {
            #expect(destination == selected, "The window stays where it is")
        } else {
            #expect(destination == .today)
        }
    }

    @Test("Mac: only the Trash and the project overview have no inspector")
    func macInspector() {
        #expect(Self.sidebar.compactMap { $0 }.filter { !$0.hasInspector } == [.projects, .trash])
    }
}
