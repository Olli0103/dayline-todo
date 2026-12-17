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
/// registers: when the repository opens, after every pull, and while a list is open after
/// every sync run. Midnight (0) until a value has been synced.
final class AccountDayStart: Sendable {
    private struct State {
        var minutes = 0
        /// Reads started, and the latest one whose answer is applied: reads can overlap
        /// (the repository opening, a pull, every open list), and an earlier read must not
        /// overwrite what a later one found.
        var started = 0
        var applied = 0
    }

    private let state = Mutex(State())

    /// The current day start, in minutes after midnight (0…360).
    var currentMinutes: Int { state.withLock { $0.minutes } }

    /// The current day start as the shared rule.
    var current: DayStart { DayStart(minutes: currentMinutes) }

    /// `now()` moved back by the day start (``DayStart/accountTime(_:in:)``): an instant
    /// whose calendar day in `calendar` is "today".
    func logicalNow(
        _ now: @escaping @Sendable () -> Date, calendar: Calendar
    ) -> @Sendable () -> Date {
        { self.current.accountTime(now(), in: calendar) }
    }

    /// The account's day now, in the zone `calendars` has now.
    private func today(_ now: @Sendable () -> Date, calendars: CalendarProvider) -> CalendarDay {
        current.day(of: now(), in: calendars.current)
    }

    /// Reads the synced value from `store`; keeps the current one when the read fails or a
    /// read started later has already answered.
    func reload(from store: any LocalStore) async {
        let read = state.withLock { state in
            state.started += 1
            return state.started
        }
        guard let value = try? await UserPreferences.dayStartMinutes(in: store) else { return }
        state.withLock { state in
            guard read > state.applied else { return }
            state.minutes = value
            state.applied = read
        }
    }

    /// Signals when "today" may have moved although no task changed: after a sync run, the
    /// synced day start or the account's day, in the current time zone, differs from
    /// what this subscriber last saw. Each subscriber keeps its own view, so Today, Upcoming
    /// and the counts all restart. Checking after every run also catches a day change the
    /// midnight timer missed while the app was suspended: the app syncs when it comes to
    /// the foreground and every 30 s while there.
    func changes(
        store: any LocalStore, calendars: CalendarProvider, now: @escaping @Sendable () -> Date,
        activity: @escaping @Sendable () -> AsyncStream<SyncActivity>
    ) -> DayChangeSignal {
        DayChangeSignal {
            AsyncStream { continuation in
                let task = Task {
                    var seen = (minutes: self.currentMinutes, day: self.today(now, calendars: calendars))
                    for await state in activity() where !state.isSyncing {
                        await self.reload(from: store)
                        let current = (minutes: self.currentMinutes, day: self.today(now, calendars: calendars))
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
