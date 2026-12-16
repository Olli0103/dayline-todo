import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The Search destination: titles and notes across all projects, open tasks first.
///
/// Search always runs over the local copy (the server has no search endpoint,
/// server-contract.md "Search fields"); while offline the screen says so
/// (``isOffline``).
///
/// The store is queried once typing pauses (``delay``, 150 ms), not on every keystroke
/// (issue #251): each query is an observation and a full-text query over the whole
/// local copy, and while typing all but the last are thrown away. A cleared field, the
/// query the screen opens with and ``submit()`` are searched at once. While a query
/// waits, ``phase`` is ``Phase/searching`` and ``results`` keeps the previous ones, so
/// the list doesn't blank and "No Results" never shows for a query that hasn't run.
@Observable
@MainActor
public final class SearchModel {
    /// What the search shows.
    public enum Phase: Hashable, Sendable {
        /// The query is blank: explain what can be searched.
        case idle
        /// Results for the current query haven't arrived yet. ``results`` still holds
        /// the previous ones, so the list doesn't blank while typing.
        case searching
        case noResults
        case results
    }

    /// The latest results, for ``resultsQuery``.
    public private(set) var results: [TaskItem] = []
    /// The trimmed query that ``results`` belong to.
    public private(set) var resultsQuery = ""

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    /// How long typing must pause before the store is queried.
    public let delay: Duration

    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var queries: AsyncStream<QueryChange>.Continuation?
    @ObservationIgnored private var activeRun: UUID?
    /// The trimmed query whose store observation is running, if any.
    @ObservationIgnored private var observedQuery: String?
    private var storedQuery = ""

    /// How long typing must pause before the store is queried by default: longer than
    /// the gap between keys of steady typing, shorter than a pause anyone notices.
    public static let defaultDelay: Duration = .milliseconds(150)

    /// - Parameters:
    ///   - delay: How long typing must pause before the store is queried.
    ///   - sleep: Waits for `delay` (tests pass one they control). Cancelled when the
    ///     query changes during the wait.
    public init(
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        delay: Duration = SearchModel.defaultDelay,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.delay = delay
        self.sleep = sleep
    }

    /// The text in the search field. Setting it starts a new search once typing pauses
    /// for ``delay``; clearing it (a blank query) takes effect at once.
    public var query: String {
        get { storedQuery }
        set {
            guard newValue != storedQuery else { return }
            storedQuery = newValue
            queries?.yield(QueryChange(query: newValue, waits: !Self.trimmed(newValue).isEmpty))
        }
    }

    /// Searches for the current query now, without waiting for the pause: the search
    /// field's Search key or Return.
    public func submit() {
        queries?.yield(QueryChange(query: storedQuery, waits: false))
    }

    /// The query without surrounding whitespace.
    public var trimmedQuery: String {
        Self.trimmed(storedQuery)
    }

    public var phase: Phase {
        if trimmedQuery.isEmpty { return .idle }
        if resultsQuery != trimmedQuery { return .searching }
        return results.isEmpty ? .noResults : .results
    }

    /// `true` while ``run()`` follows the query (for tests).
    var isRunning: Bool { queries != nil }

    /// `true` while offline: results come from the copy on this device only.
    public var isOffline: Bool { status.isOffline }

    /// Searches until the calling task is cancelled, following every change of
    /// ``query``. Only the latest query is observed; a new one is observed once typing
    /// pauses for ``delay``. The query the run starts with is searched at once.
    public func run() async {
        let (stream, continuation) = AsyncStream.makeStream(
            of: QueryChange.self, bufferingPolicy: .bufferingNewest(1))
        let run = UUID()
        activeRun = run
        queries = continuation
        continuation.yield(QueryChange(query: storedQuery, waits: false))
        var current: Task<Void, Never>?
        var currentQuery: String?
        for await change in stream {
            let trimmed = Self.trimmed(change.query)
            // Only whitespace changed: the waiting or running search already is this one.
            // A submit still ends the wait.
            if trimmed == currentQuery, change.waits || observedQuery == trimmed { continue }
            current?.cancel()
            observedQuery = nil
            currentQuery = trimmed
            current = Task { [delay, sleep] in
                if change.waits {
                    do { try await sleep(delay) } catch { return }
                    guard !Task.isCancelled else { return }
                }
                await self.observe(trimmed)
            }
        }
        current?.cancel()
        if activeRun == run {
            queries = nil
            observedQuery = nil
        }
    }

    /// Completes the task (or reopens it) with undo toast. Search keeps completed
    /// tasks, so the row stays; the completion haptic plays once it is stored (issue #36).
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }

    /// The project name a row shows.
    public func projectName(for task: TaskItem) -> String? {
        projects.name(for: task.projectID)
    }

    /// Follows the store's results for `trimmed` until cancelled.
    private func observe(_ trimmed: String) async {
        // Replaced before it started: a newer query is on its way.
        guard !Task.isCancelled else { return }
        observedQuery = trimmed
        guard !trimmed.isEmpty else {
            results = []
            resultsQuery = ""
            return
        }
        for await results in repository.searchRows(trimmed) {
            guard !Task.isCancelled else { return }
            self.results = results
            resultsQuery = trimmed
        }
    }

    private static func trimmed(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A change of the query for ``run()``.
    private struct QueryChange: Sendable {
        var query: String
        /// `false` to search at once instead of after the pause.
        var waits: Bool
    }
}
