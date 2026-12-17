import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// The day-change signal (``Repository/dayChanges()``, audit C-1) reaches the windows' lists:
/// they read the account's repository through ``WorkspaceScopedRepository``, and previews
/// and tests simulate the day start on ``FixtureRepository``.
@Suite("Day changes: the fixture and the workspace scope", .timeLimit(.minutes(1)))
struct WorkspaceDayChangeTests {
    private let calendar = Fixtures.referenceCalendar

    /// `hour:minute` Berlin time on `day` March 2026 (Wednesday the 11th).
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    @Test("The workspace-scoped repository passes the account's day changes on")
    func workspaceScopeForwards() async {
        let base = FixtureRepository(calendar: calendar, now: { Fixtures.referenceDate })
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "test", store: InMemoryWorkspaceChoiceStore()))
        // Subscribed when the stream is made, so the signal below is kept for it.
        var changes = scoped.dayChanges().makeAsyncIterator()

        await base.simulateDayChange()

        #expect(await changes.next() != nil)
    }

    @Test("The fixture's simulated day start recomputes Today with the clock's time and signals the change")
    func fixtureDayStart() async {
        let clock = SettableClock(date(11, 23, 30))
        let thursday = TaskItem(
            id: "thu", title: "Synthetic Thursday task", due: .allDay(CalendarDay(year: 2026, month: 3, day: 12)),
            createdAt: date(1, 9))
        let repository = FixtureRepository(tasks: [thursday], calendar: calendar, now: { clock.now })
        var changes = repository.dayChanges().makeAsyncIterator()
        var today = repository.today().makeAsyncIterator()
        #expect(await today.next()?.today.isEmpty == true)

        clock.set(date(12, 0, 30))
        await repository.simulateDayChange()

        #expect(await changes.next() != nil)
        #expect(await today.next()?.today.map(\.id) == ["thu"])
    }
}

/// A clock the test sets by hand.
private final class SettableClock: Sendable {
    private let date: Mutex<Date>

    init(_ date: Date) { self.date = Mutex(date) }

    var now: Date { date.withLock { $0 } }

    func set(_ date: Date) { self.date.withLock { $0 = date } }
}
