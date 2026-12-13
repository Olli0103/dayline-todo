import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Search queries the local store once typing pauses, not on every keystroke (issue #251,
/// finding P4 of docs/acceptance/m6.md). The pause is a sleep the tests control, so nothing
/// here waits for real time to pass.
@Suite("Search: query once typing pauses")
@MainActor
struct SearchDebounceTests {
    private struct Harness {
        let search: SearchModel
        let repository: SearchRecordingRepository
        let sleeper: SearchPauseSleeper
        let lists: TaskLists
        let tasks: [Task<Void, Never>]

        func cancel() {
            for task in tasks { task.cancel() }
        }
    }

    /// A search model on the English sample data, following its query, whose pause ends
    /// when the test says so. `query` is the query it starts with.
    private func harness(query: String = "", holding held: Set<String> = []) async -> Harness {
        let base = makeRepository()
        let (lists, listsRun) = makeLists(base)
        let repository = SearchRecordingRepository(base, holding: held)
        let sleeper = SearchPauseSleeper()
        let search = SearchModel(
            repository: repository, undo: lists.undo, status: lists.status, projects: lists.projects,
            delay: .milliseconds(150), sleep: sleeper.sleep)
        search.query = query
        let run = Task { await search.run() }
        #expect(await eventually { search.isRunning })
        return Harness(search: search, repository: repository, sleeper: sleeper, lists: lists, tasks: [listsRun, run])
    }

    /// Types `text` one character at a time and waits until the model has seen each
    /// keystroke (its pause started) before the next one. The model keeps only the newest
    /// query change (`bufferingNewest(1)`), so a keystroke typed before the model saw the
    /// one before replaces it, as fast typing does in the app. A wait of at most 500 ms
    /// whose result was ignored let that happen on a loaded Linux runner (issue #302):
    /// fewer pauses started than keys were typed. The wait is for the condition, and a
    /// keystroke the model never saw fails here, naming it.
    private func type(
        _ text: String, into harness: Harness, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        var typed = harness.search.query
        for character in text {
            typed.append(character)
            let started = harness.sleeper.started
            harness.search.query = typed
            #expect(
                await eventually { harness.sleeper.started > started },
                "The model saw \"\(typed)\" (pauses started: \(harness.sleeper.started))",
                sourceLocation: sourceLocation)
        }
    }

    @Test("Typing a word queries the store once, after the pause, with the last text")
    func onePerPause() async {
        let h = await harness()
        defer { h.cancel() }
        #expect(await eventually { h.search.resultsQuery == "" && h.repository.queries.isEmpty })

        await type("milk", into: h)
        #expect(h.sleeper.started == 4, "Each keystroke starts the pause again")
        #expect(h.sleeper.waiting == 1, "Only the last keystroke's pause is still waiting")
        #expect(await staysTrue { h.repository.queries.isEmpty }, "Nothing is queried while typing")
        #expect(h.search.phase == .searching)

        h.sleeper.wakeAll()
        #expect(await eventually { h.search.phase == .results })
        #expect(h.repository.queries == ["milk"])
        #expect(h.search.results.map(\.id) == [T.buyMilk.en])
    }

    @Test("Results stay while the pause runs, and No Results never shows for a query that hasn't run")
    func searchingDuringPause() async {
        let h = await harness()
        defer { h.cancel() }
        h.search.query = "milk"
        #expect(await eventually { h.sleeper.waiting == 1 })
        h.sleeper.wakeAll()
        #expect(await eventually { h.search.phase == .results })

        await type("zzz", into: h)
        #expect(h.search.phase == .searching)
        #expect(h.search.results.map(\.id) == [T.buyMilk.en], "The list doesn't blank while typing")
        #expect(h.search.groupedResults?.isNothingFound == false, "Not \"No Results\" before the search ran")

        h.sleeper.wakeAll()
        #expect(await eventually { h.search.phase == .noResults })
        #expect(h.search.groupedResults?.isNothingFound == true)
        #expect(h.repository.queries == ["milk", "milkzzz"])
    }

    @Test("Clearing the field takes effect at once and drops the waiting query")
    func clearingIsImmediate() async {
        let h = await harness()
        defer { h.cancel() }
        h.search.query = "milk"
        #expect(await eventually { h.sleeper.waiting == 1 })
        h.sleeper.wakeAll()
        #expect(await eventually { h.search.phase == .results })

        h.search.query = "pla"
        #expect(await eventually { h.sleeper.waiting == 1 })
        let started = h.sleeper.started
        h.search.query = "  "
        #expect(h.search.phase == .idle)
        #expect(await eventually { h.search.results.isEmpty && h.search.resultsQuery == "" }, "No pause to clear")
        #expect(h.sleeper.waiting == 0, "The waiting query is dropped")
        #expect(h.sleeper.started == started, "A blank query doesn't wait")
        #expect(await staysTrue { h.repository.queries == ["milk"] }, "The dropped query never reaches the store")
    }

    @Test("Submitting searches at once, without waiting for the pause")
    func submitIsImmediate() async {
        let h = await harness()
        defer { h.cancel() }
        h.search.query = "milk"
        #expect(await eventually { h.sleeper.waiting == 1 })

        h.search.submit()
        #expect(await eventually { h.search.phase == .results }, "No wake needed")
        #expect(h.sleeper.waiting == 0, "The pause was ended")
        #expect(h.repository.queries == ["milk"])

        h.search.submit()
        #expect(await staysTrue { h.repository.queries == ["milk"] }, "Submitting again doesn't query again")
    }

    @Test("The query the screen opens with is searched at once")
    func restoredQueryIsImmediate() async {
        let h = await harness(query: "milk")
        defer { h.cancel() }
        #expect(await eventually { h.search.phase == .results })
        #expect(h.sleeper.started == 0)
        #expect(h.repository.queries == ["milk"])
    }

    @Test("A change of whitespace only keeps the running search")
    func whitespaceKeepsSearch() async {
        let h = await harness(query: "milk")
        defer { h.cancel() }
        #expect(await eventually { h.search.phase == .results })

        h.search.query = "milk "
        #expect(h.search.phase == .results, "The trimmed query is unchanged")
        h.search.query = " milk"
        #expect(await staysTrue { h.sleeper.started == 0 && h.repository.queries == ["milk"] })
        #expect(h.search.phase == .results)
    }

    @Test("An older query's results never replace a newer one's")
    func olderResultsNeverWin() async {
        let h = await harness(holding: ["milk"])
        defer { h.cancel() }
        h.search.query = "milk"
        h.search.submit()
        #expect(await eventually { h.repository.queries == ["milk"] })

        h.search.query = "plants"
        h.search.submit()
        #expect(await eventually { h.search.resultsQuery == "plants" })
        let plants = h.search.results.map(\.id)
        #expect(plants.contains(T.waterPlants.en))

        // The store answers the replaced query late.
        let milk = await h.repository.base.searchSnapshot("milk")
        #expect(!milk.isEmpty)
        h.repository.deliver(milk, for: "milk")
        #expect(await staysTrue { h.search.resultsQuery == "plants" && h.search.results.map(\.id) == plants })
    }

    @Test("The model's own pause, with the real clock, still finds the task")
    func realClock() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        #expect(lists.search.delay == SearchModel.defaultDelay)
        #expect(SearchModel.defaultDelay == .milliseconds(150))
        lists.search.query = "milk"
        #expect(await eventually { lists.search.phase == .results })
        #expect(lists.search.results.map(\.id) == [T.buyMilk.en])
    }
}

/// A sleep that returns only when the test says so, or throws when its task is cancelled
/// (as `Task.sleep` does).
private final class SearchPauseSleeper: Sendable {
    private struct State {
        var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var started = 0
    }

    private let state = Mutex(State())

    /// How many sleeps are waiting.
    var waiting: Int { state.withLock { $0.waiting.count } }
    /// How many sleeps were started, cancelled ones included.
    var started: Int { state.withLock { $0.started } }

    @Sendable func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state -> Bool in
                    state.started += 1
                    if Task.isCancelled { return true }
                    state.waiting[id] = continuation
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = state.withLock { $0.waiting.removeValue(forKey: id) }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Ends every waiting sleep.
    func wakeAll() {
        let waiting = state.withLock { state in
            defer { state.waiting.removeAll() }
            return Array(state.waiting.values)
        }
        for continuation in waiting { continuation.resume() }
    }
}

/// The sample repository, recording every search the model starts. Searches for the
/// queries in `held` answer only through ``deliver(_:for:)``.
private final class SearchRecordingRepository: Repository {
    let base: FixtureRepository
    private let held: Set<String>
    private let state = Mutex<(queries: [String], continuations: [String: AsyncStream<[TaskItem]>.Continuation])>(
        ([], [:]))

    init(_ base: FixtureRepository, holding held: Set<String>) {
        self.base = base
        self.held = held
    }

    /// The searched queries, in order.
    var queries: [String] { state.withLock { $0.queries } }

    /// Answers a held search for `query`.
    func deliver(_ results: [TaskItem], for query: String) {
        _ = state.withLock { $0.continuations[query] }?.yield(results)
    }

    func search(_ text: String) -> AsyncStream<[TaskItem]> {
        guard held.contains(text) else {
            state.withLock { $0.queries.append(text) }
            return base.search(text)
        }
        let (stream, continuation) = AsyncStream.makeStream(of: [TaskItem].self)
        state.withLock { state in
            state.queries.append(text)
            state.continuations[text] = continuation
        }
        return stream
    }

    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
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
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}
