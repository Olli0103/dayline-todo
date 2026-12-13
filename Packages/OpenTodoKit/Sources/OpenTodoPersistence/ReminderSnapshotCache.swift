import OpenTodoModel
import Synchronization

/// Shares one projection of a store's committed revision across reminder consumers.
/// Reads and invalidations are serialized by the owning store.
package final class ReminderSnapshotCache: Sendable {
    private struct State {
        var snapshot: ReminderSnapshot?
        var revision: UInt64 = 0
        var observers: [UInt64: AsyncStream<Void>.Continuation] = [:]
        var nextObserver: UInt64 = 0
    }

    private let state = Mutex(State())

    package init() {}

    package var revision: UInt64 { state.withLock { $0.revision } }

    package func snapshot(read: () throws -> ReminderSnapshot) rethrows -> ReminderSnapshot {
        if let snapshot = state.withLock({ $0.snapshot }) { return snapshot }
        let snapshot = try read()
        state.withLock { $0.snapshot = snapshot }
        return snapshot
    }

    package func invalidate() {
        let observers = state.withLock { state in
            state.revision &+= 1
            state.snapshot = nil
            return state.observers.values
        }
        for observer in observers { observer.yield() }
    }

    package func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = state.withLock { state in
            let id = state.nextObserver
            state.nextObserver &+= 1
            state.observers[id] = continuation
            return id
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.observers[id] = nil }
        }
        return stream
    }
}
