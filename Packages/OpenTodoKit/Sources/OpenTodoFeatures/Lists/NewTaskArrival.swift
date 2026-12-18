import Foundation
import Observation
import OpenTodoModel

/// The task a window has just created, whose row comes in with a short motion (the design
/// system's `arrivingTask`).
///
/// Every window has its own (``TaskFeedback/arrival``), and only the Quick Add of that window
/// shows a task here (``QuickAddModel/arrival``). So on iPad and Mac, with two windows of one
/// account, only the window that saved the task moves its row. The other one lists the task
/// too, from the repository, without the motion, and a save there never cuts this window's
/// motion short (audit U3).
///
/// A newer task takes over at once and has its full time: the end of an earlier one's never
/// clears it.
@Observable
@MainActor
public final class NewTaskArrival {
    /// How long a task counts as arriving: the row's motion, with room to start it.
    public static let duration: Duration = .milliseconds(850)

    /// The task whose row is coming in, `nil` once its time is up.
    public private(set) var id: TaskID?

    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private let wait: @MainActor @Sendable (Duration) async throws -> Void

    public init() {
        self.wait = { try await Task.sleep(for: $0) }
    }

    /// - Parameter wait: Suspends for a duration; tests pass one they end themselves.
    init(wait: @escaping @MainActor @Sendable (Duration) async throws -> Void) {
        self.wait = wait
    }

    /// `id`'s row comes in now, in this window only, in place of any other.
    public func show(_ id: TaskID) {
        expiry?.cancel()
        self.id = id
        // The window can close meanwhile; the wait doesn't keep its arrival.
        expiry = Task { [weak self, wait] in
            do { try await wait(Self.duration) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.id = nil
            self.expiry = nil
        }
    }
}
