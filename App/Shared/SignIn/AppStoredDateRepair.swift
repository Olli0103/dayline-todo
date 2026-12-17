import OpenTodoRepository
import os

/// Starts the one-time repair of dates that builds before #82 stored in the user's own
/// calendar (finding A-1, `LiveRepository.repairStoredDatesOnce()`) for the live account
/// the app opened, and logs what it did.
///
/// The repository runs it once per account, after the account's first completed sync, and
/// keeps its report; this only starts it whenever an account opens and stops waiting when
/// the account closes. The log holds counts only, nothing about the tasks.
@MainActor
final class AppStoredDateRepair {
    static let shared = AppStoredDateRepair()

    private static let log = Logger(subsystem: "OpenTodo", category: "StoredDateRepair")
    private var repository: LiveRepository?
    private var running: Task<Void, Never>?

    /// Runs the repair for `repository`, the live account's; `nil` (signed out, fixture
    /// data) stops a run that still waits for the previous account's first sync.
    func follow(_ repository: (any Repository)?) {
        let live = repository as? LiveRepository
        guard live !== self.repository else { return }
        running?.cancel()
        running = nil
        self.repository = live
        guard let live else { return }
        running = Task {
            do {
                guard let report = try await live.repairStoredDatesOnce() else { return }
                Self.log.notice(
                    "Stored dates: \(report.repaired.count) repaired, \(report.left.count) left, \(report.rederived.count) rows derived anew"
                )
            } catch is CancellationError {
                // The account closed before its first sync: it runs when it opens again.
            } catch {
                Self.log.error("Stored dates could not be repaired; trying again at the next launch: \(error)")
            }
        }
    }
}
