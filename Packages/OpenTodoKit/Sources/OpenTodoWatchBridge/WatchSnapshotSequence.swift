import Foundation
import OpenTodoModel
import Synchronization

/// The iPhone's running numbers for its snapshots (``TodaySnapshot/Order``), so the Watch
/// knows which of two is newer even after the iPhone's clock was corrected backwards.
///
/// One for the app, over all accounts: numbers only ever grow within a series. The app keeps
/// the series and the highest number it may have used; numbers are reserved in blocks, so
/// the file is not written for every snapshot, and a restart skips the rest of a block.
/// When the stored count is missing, unreadable or cannot be saved, a new random series
/// starts, which the Watch takes from its first snapshot on, as long as it is not older by
/// the clock than the one the Watch shows (``TodaySnapshot/supersedes(_:now:)``); that is
/// always safe, so the file needs no backup and is best kept out of one: a count restored
/// from an old backup would run behind the Watch's.
public final class WatchSnapshotSequence: Sendable {
    /// What is kept on disk.
    private struct Stored: Codable {
        var series: String
        /// Every number below it may have been used.
        var limit: Int
    }

    private struct State {
        var series: String
        var next: Int
        var limit: Int
    }

    static let blockSize = 100

    private let storage: any WatchBridgeStorage
    private let state = Mutex<State?>(nil)

    /// - Parameter storage: where the count is kept; in memory by default (a new series at
    ///   every start).
    public init(storage: any WatchBridgeStorage = InMemoryWatchBridgeStorage()) {
        self.storage = storage
    }

    /// The order of the next snapshot.
    public func next() -> TodaySnapshot.Order {
        state.withLock { state in
            var current = state ?? restored()
            if current.next >= current.limit {
                current.limit = current.next + Self.blockSize
                if !storage.saveValue(Stored(series: current.series, limit: current.limit)) {
                    // Going on would repeat numbers after a restart.
                    current = State(series: Self.newSeries(), next: 1, limit: 1 + Self.blockSize)
                }
            }
            let order = TodaySnapshot.Order(series: current.series, number: current.next)
            current.next += 1
            state = current
            return order
        }
    }

    /// Starts a new series, as if the count were lost: at sign-out, so nothing kept on the
    /// device links the next account's snapshots to the previous account's. The old series
    /// is replaced on disk at once; when that fails, the next number tries again, and a new
    /// series is used either way.
    public func restart() {
        state.withLock { state in
            let fresh = State(series: Self.newSeries(), next: 1, limit: 1)
            _ = storage.saveValue(Stored(series: fresh.series, limit: fresh.limit))
            state = fresh
        }
    }

    private func restored() -> State {
        if let stored = storage.loadValue(Stored.self), stored.limit > 0, stored.limit < Int.max - Self.blockSize {
            return State(series: stored.series, next: stored.limit, limit: stored.limit)
        }
        return State(series: Self.newSeries(), next: 1, limit: 1)
    }

    private static func newSeries() -> String { UUID().uuidString }
}
