import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization

/// The account's day start (`user_prefs.day_start`) as ``LiveRepository`` applies it to
/// Today, Upcoming and the counts.
///
/// "The day start `day_start` … is read on each device as a rule for which calendar day is
/// "today"" (upstream docs/sync.md v1.15.0, "Date and time preferences"); with 04:00, at
/// 01:30 Thursday it is still Wednesday (server-contract.md, "Day start"). The list rules
/// (``TodayBucketing``, ``UpcomingGrouping``, ``OpenTaskCounts``) only ask which calendar
/// day `now` falls on, so the repository hands them `now` moved back by the day start
/// (``DayStart/accountTime(_:in:)``, on the wall clock): a time before the day start counts
/// as the previous day.
///
/// The value is read with ``UserPreferences/dayStartMinutes(in:)`` from the synced
/// registers: when a stream starts and after every sync run. Midnight (0) until a value
/// has been synced.
final class AccountDayStart: Sendable {
    private let minutes = Mutex(0)

    /// The current day start, in minutes after midnight (0…360).
    var currentMinutes: Int { minutes.withLock { $0 } }

    /// The current day start as the shared rule.
    var current: DayStart { DayStart(minutes: currentMinutes) }

    /// `now()` moved back by the day start (``DayStart/accountTime(_:in:)``): an instant
    /// whose calendar day in `calendar` is "today".
    func logicalNow(
        _ now: @escaping @Sendable () -> Date, calendar: Calendar
    ) -> @Sendable () -> Date {
        { self.current.accountTime(now(), in: calendar) }
    }

    /// Reads the synced value from `store`; keeps the current one when the read fails.
    func reload(from store: any LocalStore) async {
        guard let value = try? await UserPreferences.dayStartMinutes(in: store) else { return }
        minutes.withLock { $0 = value }
    }

    /// Signals when "today" may have moved although no task changed: after a sync run, the
    /// synced day start or the logical day (``logicalNow(_:calendar:)``) differs from
    /// what this subscriber last saw. Each subscriber keeps its own view, so Today, Upcoming
    /// and the counts all restart. Checking after every run also catches a day change the
    /// midnight timer missed while the app was suspended: the app syncs when it comes to
    /// the foreground and every 30 s while there.
    func changes(
        store: any LocalStore, calendar: Calendar, now: @escaping @Sendable () -> Date,
        activity: @escaping @Sendable () -> AsyncStream<SyncActivity>
    ) -> DayChangeSignal {
        let logicalNow = logicalNow(now, calendar: calendar)
        return DayChangeSignal {
            AsyncStream { continuation in
                let task = Task {
                    var seen = (minutes: self.currentMinutes, day: CalendarDay(logicalNow(), in: calendar))
                    for await state in activity() where !state.isSyncing {
                        await self.reload(from: store)
                        let current = (minutes: self.currentMinutes, day: CalendarDay(logicalNow(), in: calendar))
                        guard current != seen, !Task.isCancelled else { continue }
                        seen = current
                        continuation.yield()
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
}
