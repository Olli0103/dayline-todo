import Foundation
import Network

/// Reports whether the network path is satisfied, on the main actor, for the sync
/// triggers (`SyncScheduler.networkPathChanged(isSatisfied:)`: `.networkAvailable` when it
/// comes back). Runs for the app's lifetime.
@MainActor
final class NetworkPathObserver {
    private let monitor = NWPathMonitor()

    /// Starts observing; `handler` gets the current status at once and every change.
    func start(_ handler: @escaping @MainActor @Sendable (Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            let isSatisfied = path.status == .satisfied
            MainActor.assumeIsolated { handler(isSatisfied) }
        }
        // The main queue keeps the reports in order and on the main actor.
        monitor.start(queue: .main)
    }
}
