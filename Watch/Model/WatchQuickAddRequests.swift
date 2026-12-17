import Foundation
import Observation
import OpenTodoExtensionBridge

/// The New Task control's requests to open dictation (audit G-20; ``WatchNewTaskIntent``).
///
/// The control's intent leaves a request in the Watch's App Group folder and opens the app.
/// The app takes it when it becomes active (``check()``), or at once when the system ran the
/// intent in the app's own process (``start()``). Today's list then opens dictation
/// (``isPending``, taken by ``WatchTodayView``), exactly once: a request is taken once, and
/// only while it is fresh (`SharedOpenRequest.isFresh(at:)`).
@Observable
@MainActor
final class WatchQuickAddRequests {
    /// Whether dictation should open, until the Today list takes it (``take()``).
    private(set) var isPending = false
    @ObservationIgnored private let container: SharedContainer?
    @ObservationIgnored private let now: () -> Date

    /// - Parameter container: the Watch's App Group folder; `nil` without one, when no
    ///   request can arrive.
    init(container: SharedContainer?, now: @escaping () -> Date = { Date() }) {
        self.container = container
        self.now = now
    }

    /// Listens for the control's intent in this process. At launch.
    func start() {
        WatchAppGroup.openRequested = { [weak self] in self?.check() }
    }

    /// Takes the waiting request, if it is fresh. When the app becomes active.
    func check() {
        guard let request = container?.takeOpenRequest(now: now()) else { return }
        switch request.place {
        case .quickAdd: isPending = true
        }
    }

    /// Whether to open dictation now; afterwards not again until the next request.
    func take() -> Bool {
        defer { isPending = false }
        return isPending
    }
}
