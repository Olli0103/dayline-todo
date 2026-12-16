import Foundation
import OpenTodoModel
import Synchronization

/// Holds the task that currently forwards a stream, so it can be replaced and cancelled
/// from other tasks.
final class TaskSlot: Sendable {
    private let task = Mutex<Task<Void, Never>?>(nil)

    /// Cancels the current task and stores `next`.
    func replace(with next: Task<Void, Never>?) {
        let previous = task.withLock { slot in
            let previous = slot
            slot = next
            return previous
        }
        previous?.cancel()
    }

    func cancel() { replace(with: nil) }
}

/// Signals a local change that no store observation reports, such as a value in
/// `sync_meta` (issue #299). Every ``stream()`` yields once per ``signal()``.
final class ChangeSignal: Sendable {
    private let subscribers = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    /// A new stream of signals, until it is cancelled.
    func stream() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let token = UUID()
        subscribers.withLock { $0[token] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.subscribers.withLock { _ = $0.removeValue(forKey: token) }
        }
        return stream
    }

    func signal() {
        for subscriber in subscribers.withLock({ Array($0.values) }) { subscriber.yield() }
    }
}

/// Signals when the calendar day changes, so that Today, Upcoming and the counts are
/// re-evaluated: the store's queries only re-run after a write, not at midnight on their
/// own (WP-22).
public struct DayChangeSignal: Sendable {
    /// Returns a new stream that yields once per day change until it is cancelled.
    public var changes: @Sendable () -> AsyncStream<Void>

    public init(changes: @escaping @Sendable () -> AsyncStream<Void>) {
        self.changes = changes
    }

    /// Never signals (tests, previews).
    public static let never = DayChangeSignal { AsyncStream { $0.finish() } }

    /// Signals one second after every start of day in `calendar`, sleeping with `clock`.
    ///
    /// A timer alone is late when the device slept through midnight or the user changed
    /// the clock; ``LiveRepository`` therefore also re-evaluates after every sync run that
    /// finds the day changed, and the app syncs when it comes to the foreground and every
    /// 30 s while there (WP-24). Use ``merging(_:)`` to add other signals.
    public static func midnight(calendar: Calendar, clock: LiveRepositoryClock) -> DayChangeSignal {
        dayStarts(calendar: calendar, clock: clock) { .midnight }
    }

    /// Signals one second after every start of the account's day (``DayStart``, read again
    /// before each wait, so a changed day start counts from the next wait on), sleeping
    /// with `clock`. Worked out on the wall clock, so a daylight-saving night still wakes
    /// at the day start (issue #218). See ``midnight(calendar:clock:)`` for why a timer is
    /// not enough on its own.
    static func dayStarts(
        calendar: Calendar, clock: LiveRepositoryClock, dayStart: @escaping @Sendable () -> DayStart
    ) -> DayChangeSignal {
        dayStarts(calendars: .fixed(calendar), clock: clock, dayStart: dayStart)
    }

    /// The same in the zone of `calendars`: when that changes, the wait under way is
    /// replaced by one for the next day start of the new zone. The change itself is not
    /// signalled here; merge ``CalendarProvider/changes`` for that.
    static func dayStarts(
        calendars: CalendarProvider, clock: LiveRepositoryClock, dayStart: @escaping @Sendable () -> DayStart
    ) -> DayChangeSignal {
        DayChangeSignal {
            AsyncStream { continuation in
                let timer = TaskSlot()
                let wait: @Sendable () -> Task<Void, Never> = {
                    Task {
                        while !Task.isCancelled {
                            let now = clock.now()
                            let rule = dayStart()
                            let calendar = calendars.current
                            let today = rule.day(of: now, in: calendar)
                            guard let next = rule.start(of: today.adding(days: 1), in: calendar) else { break }
                            do {
                                try await clock.sleep(max(1, next.timeIntervalSince(now) + 1))
                            } catch {
                                break
                            }
                            // A wait that was replaced says nothing about the new zone's day.
                            guard !Task.isCancelled else { break }
                            continuation.yield()
                        }
                        // A replaced wait leaves the stream to the next one.
                        if !Task.isCancelled { continuation.finish() }
                    }
                }
                let driver = Task {
                    let changes = calendars.changes()
                    timer.replace(with: wait())
                    for await _ in changes {
                        guard !Task.isCancelled else { break }
                        timer.replace(with: wait())
                    }
                    if Task.isCancelled { timer.cancel() }
                }
                continuation.onTermination = { _ in
                    driver.cancel()
                    timer.cancel()
                }
            }
        }
    }

    /// Signals whenever this signal or `other` does.
    public func merging(_ other: DayChangeSignal) -> DayChangeSignal {
        let first = changes
        let second = other.changes
        return DayChangeSignal {
            AsyncStream { continuation in
                let task = Task {
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask { for await _ in first() { continuation.yield() } }
                        group.addTask { for await _ in second() { continuation.yield() } }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    /// Forwards the stream `subscribe` returns and subscribes again on every day change,
    /// so a store query that depends on "today" (Today, Upcoming, the counts) is
    /// re-evaluated at midnight without any write. Cancel the iterating task to stop.
    func restarting<Element: Sendable>(
        _ subscribe: @escaping @Sendable () -> AsyncStream<Element>
    ) -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: .bufferingNewest(1))
        let changes = changes
        let forwarding = TaskSlot()
        let forward: @Sendable () -> Task<Void, Never> = {
            Task {
                for await value in subscribe() {
                    continuation.yield(value)
                }
            }
        }
        let driver = Task {
            forwarding.replace(with: forward())
            defer { forwarding.cancel() }
            guard !Task.isCancelled else { return }
            for await _ in changes() {
                guard !Task.isCancelled else { break }
                forwarding.replace(with: nil)
                forwarding.replace(with: forward())
            }
        }
        continuation.onTermination = { _ in
            driver.cancel()
            forwarding.cancel()
        }
        return stream
    }
}

extension AsyncStream where Element: Sendable {
    /// The stream's elements through `transform`, without consecutive repeats. Cancel the
    /// iterating task to stop; the source is then no longer iterated.
    func mapDistinct<Value: Equatable & Sendable>(
        _ transform: @escaping @Sendable (Element) -> Value
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var last: Value?
            for await element in self {
                let value = transform(element)
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
