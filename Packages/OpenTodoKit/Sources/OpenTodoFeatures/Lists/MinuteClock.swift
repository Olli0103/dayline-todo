import Foundation
import Observation

/// The time the rows of a window name their dates from, moved on once a minute: one clock
/// for every row, instead of a timer in each.
///
/// Due texts depend on it ("Today" becomes "Overdue since yesterday" at the day start).
/// Whoever reads ``now`` follows it; ``run()`` drives it while the window is in use.
@Observable
@MainActor
public final class MinuteClock {
    /// The time of the latest step. Changes at most once per minute.
    public private(set) var now: Date

    @ObservationIgnored private let time: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    /// - Parameters:
    ///   - time: The wall clock. Injected so tests control time.
    ///   - sleep: Waits for the next minute.
    public init(
        time: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.time = time
        self.sleep = sleep
        now = time()
    }

    /// Follows the wall clock, a step at each full minute, until the calling task is
    /// cancelled. Steps at once when it starts, so a window that comes back to the front
    /// after hours does not wait for the next minute.
    public func run() async {
        while !Task.isCancelled {
            step()
            do { try await sleep(Self.untilNextMinute(after: time())) } catch { return }
        }
    }

    /// Takes over the wall clock's time once it is in another minute, also an earlier one
    /// (the user set the clock back). Within the same minute nothing changes, so no row is
    /// drawn again for it.
    private func step() {
        let date = time()
        guard Self.minute(of: date) != Self.minute(of: now) else { return }
        now = date
    }

    private static func minute(of date: Date) -> Double {
        (date.timeIntervalSinceReferenceDate / 60).rounded(.down)
    }

    /// The time left of `date`'s minute, never zero: a sleep that ends a little early only
    /// sleeps again.
    static func untilNextMinute(after date: Date) -> Duration {
        let seconds = date.timeIntervalSinceReferenceDate
        return .seconds(max(0.01, (minute(of: date) + 1) * 60 - seconds))
    }
}
