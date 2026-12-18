import Dispatch
import Foundation
import GRDB
import OpenTodoModel
import Synchronization

/// One observed query of ``SQLiteLocalStore``, kept alive until its stream is dropped.
///
/// GRDB ends an observation at its first error. Here the stream stays open instead, keeps
/// its last value and starts the query again: after `retryDelay`, or at once when the user
/// asks (``ReadHealthMonitor/retry()``). What the query could not read goes to `health`.
final class QueryObservation<Value: Sendable & Equatable>: Sendable {
    private struct Result: Sendable, Equatable {
        /// `nil` when a stored value the whole result depends on cannot be decoded. The
        /// query is still observed, so the commit that repairs the value is noticed.
        var value: Value?
        var unreadable: Set<String>
    }

    private struct State {
        var cancellable: AnyDatabaseCancellable?
        var retry: Task<Void, Never>?
        var last: Value?
        /// Names the running observation; events of an earlier one are dropped.
        var attempt = 0
        var failures = 0
        var isEnded = false
    }

    private let writer: any DatabaseWriter
    private let queue: DispatchQueue
    private let health: ReadHealthMonitor
    private let retryDelay: @Sendable (Int) -> Duration
    private let fetch: @Sendable (Database, UnreadableTasks) throws -> Value
    private let continuation: AsyncStream<Value>.Continuation
    private let id = UUID()
    private let state = Mutex(State())

    init(
        writer: any DatabaseWriter, queue: DispatchQueue, health: ReadHealthMonitor,
        retryDelay: @escaping @Sendable (Int) -> Duration,
        continuation: AsyncStream<Value>.Continuation,
        fetch: @escaping @Sendable (Database, UnreadableTasks) throws -> Value
    ) {
        self.writer = writer
        self.queue = queue
        self.health = health
        self.retryDelay = retryDelay
        self.continuation = continuation
        self.fetch = fetch
    }

    func start() {
        health.add(id) { [weak self] in self?.restart() }
        restart()
    }

    func end() {
        let (cancellable, retry) = state.withLock { state in
            state.isEnded = true
            defer { (state.cancellable, state.retry) = (nil, nil) }
            return (state.cancellable, state.retry)
        }
        retry?.cancel()
        cancellable?.cancel()
        health.remove(id)
    }

    /// Runs the query again; after a failure only when `failed` is still the latest attempt.
    private func restart(after failed: Int? = nil) {
        let started = state.withLock { state -> (attempt: Int, old: AnyDatabaseCancellable?, retry: Task<Void, Never>?)? in
            guard !state.isEnded, failed == nil || failed == state.attempt else { return nil }
            state.attempt += 1
            defer { (state.cancellable, state.retry) = (nil, nil) }
            return (state.attempt, state.cancellable, failed == nil ? state.retry : nil)
        }
        guard let (attempt, old, retry) = started else { return }
        retry?.cancel()
        old?.cancel()

        let fetch = fetch
        let cancellable = ValueObservation.tracking { db in
            let unreadable = UnreadableTasks()
            do {
                return Result(value: try fetch(db, unreadable), unreadable: unreadable.ids)
            } catch LocalStoreError.corruptValue {
                return Result(value: nil, unreadable: unreadable.ids)
            }
        }
        .removeDuplicates()
        .start(
            in: writer, scheduling: .async(onQueue: queue),
            onError: { [weak self] _ in self?.failed(attempt) },
            onChange: { [weak self] result in self?.received(result, attempt) })
        let isCurrent = state.withLock { state in
            guard !state.isEnded, state.attempt == attempt else { return false }
            state.cancellable = cancellable
            return true
        }
        if !isCurrent { cancellable.cancel() }
    }

    private func received(_ result: Result, _ attempt: Int) {
        let (isCurrent, new) = state.withLock { state -> (Bool, Value?) in
            guard !state.isEnded, state.attempt == attempt else { return (false, nil) }
            state.failures = 0
            guard let value = result.value, value != state.last else { return (true, nil) }
            state.last = value
            return (true, value)
        }
        guard isCurrent else { return }
        health.update(
            id, unreadable: result.unreadable, isFailing: result.value == nil && result.unreadable.isEmpty)
        if let new { continuation.yield(new) }
    }

    private func failed(_ attempt: Int) {
        let failures = state.withLock { state -> Int? in
            guard !state.isEnded, state.attempt == attempt else { return nil }
            state.failures += 1
            let delay = retryDelay(state.failures)
            state.retry = Task { [weak self] in
                guard (try? await Task.sleep(for: delay)) != nil else { return }
                self?.restart(after: attempt)
            }
            return state.failures
        }
        // One failure that the first retry clears is not worth a notice.
        if let failures, failures > 1 { health.update(id, isFailing: true) }
    }
}

/// What the observed queries of a store cannot read, together (``LocalDataHealth``).
final class ReadHealthMonitor: Sendable {
    private struct Query {
        var unreadable: Set<String> = []
        var isFailing = false
        var restart: @Sendable () -> Void
    }

    private struct State {
        var queries: [UUID: Query] = [:]
        var observers: [UUID: AsyncStream<LocalDataHealth>.Continuation] = [:]
        var latest = LocalDataHealth.healthy
    }

    // Serialize publishers so an older value cannot overtake a newer one. Termination
    // needs only the state lock, which must be free while a stream is being resumed.
    private let publication = Mutex<Void>(())
    private let state = Mutex(State())

    func add(_ id: UUID, restart: @escaping @Sendable () -> Void) {
        state.withLock { $0.queries[id] = Query(restart: restart) }
    }

    func remove(_ id: UUID) {
        change { $0[id] = nil }
    }

    /// - Parameter unreadable: The tasks left out; `nil` keeps what was known.
    func update(_ id: UUID, unreadable: Set<String>? = nil, isFailing: Bool) {
        change { queries in
            if let unreadable { queries[id]?.unreadable = unreadable }
            queries[id]?.isFailing = isFailing
        }
    }

    /// Runs every failing query again now.
    func retry() {
        let failing = state.withLock { state in state.queries.values.filter(\.isFailing).map(\.restart) }
        for restart in failing { restart() }
    }

    /// The current health right away, then every change of it.
    func stream() -> AsyncStream<LocalDataHealth> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: LocalDataHealth.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        publication.withLock { _ in
            let initial = state.withLock { state in
                state.observers[id] = continuation
                return state.latest
            }
            continuation.yield(initial)
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.observers.removeValue(forKey: id) }
        }
        return stream
    }

    private func change(_ edit: (inout [UUID: Query]) -> Void) {
        publication.withLock { _ in
            let delivery = state.withLock { state -> (LocalDataHealth, [AsyncStream<LocalDataHealth>.Continuation])? in
                edit(&state.queries)
                let unreadable = state.queries.values.reduce(into: Set<String>()) { $0.formUnion($1.unreadable) }
                let health = LocalDataHealth(
                    unreadableTaskCount: unreadable.count,
                    isReadFailing: state.queries.values.contains(where: \.isFailing))
                guard health != state.latest else { return nil }
                state.latest = health
                return (health, Array(state.observers.values))
            }
            guard let (health, observers) = delivery else { return }
            for observer in observers { observer.yield(health) }
        }
    }
}
