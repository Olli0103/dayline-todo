import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge

/// Keeps the widgets' Today state (``SharedTodayState`` in the App Group folder) in step
/// with the open account's Today list and that of the next days (WP-51; a week at a
/// time, so the widgets stay right while the app does not run). Written only for a signed-in live account:
/// the app never starts one on fixture data (``AppLaunchMode/sharesDataWithExtensions``),
/// so demo tasks never reach the widgets of a device with a live account.
///
/// Each new Today list is written at most once per ``Timing/interval`` (the latest wins),
/// and only when what the widget shows changed; then `onChange` asks WidgetKit to reload.
public actor SharedTodayPublisher {
    public struct Timing: Sendable {
        /// The shortest time between two writes.
        public var interval: TimeInterval
        /// Waiting; throws when cancelled.
        public var sleep: @Sendable (TimeInterval) async throws -> Void

        public init(
            interval: TimeInterval = 1,
            sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            }
        ) {
            self.interval = interval
            self.sleep = sleep
        }

        /// Writes at once (tests).
        public static let immediate = Timing(interval: 0, sleep: { _ in })
    }

    private let container: SharedContainer
    private let account: SharedAccount
    private let dayStartMinutes: @Sendable () -> Int?
    private let calendar: Calendar
    private let onChange: @Sendable () -> Void
    private let timing: Timing
    private let now: @Sendable () -> Date

    private var latest: TodayAhead?
    private var pending: Task<Void, Never>?
    private var isStopped = false

    /// - Parameters:
    ///   - dayStartMinutes: the account's day start as the repository applies it
    ///     (`LiveRepository.dayStartMinutes`), read for every write.
    ///   - onChange: called after the file changed (reload the widgets).
    public init(
        container: SharedContainer, account: SharedAccount, dayStartMinutes: @escaping @Sendable () -> Int? = { nil },
        calendar: Calendar = .autoupdatingCurrent, timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = { Date() },
        onChange: @escaping @Sendable () -> Void
    ) {
        self.container = container
        self.account = account
        self.dayStartMinutes = dayStartMinutes
        self.calendar = calendar
        self.timing = timing
        self.now = now
        self.onChange = onChange
    }

    /// Publishes every Today list of `today` until cancelled.
    public func run(today: AsyncStream<TodayAhead>) async {
        for await ahead in today {
            todayChanged(ahead)
        }
        pending?.cancel()
        pending = nil
    }

    /// Writes nothing more, not even a list that is waiting for its turn. The app stops the
    /// publisher of an account before it writes the next state (sign-out, account switch).
    public func stop() {
        isStopped = true
        pending?.cancel()
        pending = nil
        latest = nil
    }

    /// A new Today list.
    public func todayChanged(_ ahead: TodayAhead) {
        guard !isStopped else { return }
        latest = ahead
        guard timing.interval > 0 else {
            publish()
            return
        }
        guard pending == nil else { return }
        let (sleep, interval) = (timing.sleep, timing.interval)
        pending = Task {
            do {
                try await sleep(interval)
            } catch {
                return
            }
            self.publishPending()
        }
    }

    /// Writes `ahead` now, without waiting for the interval (after a background sync,
    /// issue #377: the app may be suspended before a waiting list has its turn). `true`
    /// when what the widgets show differs from the stored state: only then is the file
    /// written and `onChange` called (reload the widgets); an unchanged list reloads
    /// nothing, which saves WidgetKit's reload budget.
    @discardableResult
    public func publishNow(_ ahead: TodayAhead) -> Bool {
        guard !isStopped else { return false }
        latest = ahead
        pending?.cancel()
        pending = nil
        return publish()
    }

    private func publishPending() {
        pending = nil
        publish()
    }

    @discardableResult
    private func publish() -> Bool {
        guard !isStopped, let latest else { return false }
        let state = Self.state(
            account: account, ahead: latest, now: now(), calendar: calendar, dayStartMinutes: dayStartMinutes())
        guard (try? container.writeState(state)) == true else { return false }
        onChange()
        return true
    }

    /// The state the widgets get for `ahead`: the open Overdue, Today and This Evening
    /// tasks at `now` and those joining on the next days (the Watch's snapshot rules and
    /// caps), and which of them cannot be completed there (a repeating series).
    public static func state(
        account: SharedAccount, ahead: TodayAhead, now: Date, calendar: Calendar, dayStartMinutes: Int?
    ) -> SharedTodayState {
        let snapshot = TodaySnapshot(at: now, ahead: ahead, calendar: calendar, dayStartMinutes: dayStartMinutes)
        let listed = Set((snapshot.items + (snapshot.ahead ?? []).flatMap(\.items)).map(\.id))
        let blocked = ahead.tasks.filter {
            listed.contains($0.id) && ($0.isRecurring || !$0.canChangeCompletion)
        }.map(\.id)
        return SharedTodayState(account: account, today: snapshot, notCompletableTaskIDs: blocked)
    }
}

extension AppLaunchMode {
    /// Whether the app may read or write the App Group folder it shares with its widgets
    /// and extensions: only when it runs on the live account. Fixture data and the fake
    /// sign-in (UI tests, demos) never touch it, so demo tasks never reach the widgets, and
    /// nothing a widget queued for the live account is taken in by fixture data.
    public var sharesDataWithExtensions: Bool { self == .live }
}
