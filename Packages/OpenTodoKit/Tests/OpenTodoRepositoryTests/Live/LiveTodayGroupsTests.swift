import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Today's groups are worked out once per state of the list, not on every read of the
/// list's body (audit C-7), and a new day, another day start or a changed task still
/// reach them.
@Suite("Today: the groups the list shows", .timeLimit(.minutes(2)))
@MainActor
struct LiveTodayGroupsTests {
    private let calendar = Fixtures.referenceCalendar
    private var reference: CalendarDay { CalendarDay(Fixtures.referenceDate, in: calendar) }

    @Test("Reading the groups again works nothing out again")
    func readsShareOneComputation() async throws {
        let h = try await Harness(.sqlite)
        let (first, _) = try await h.create("Synthetic first", due: .allDay(reference))
        let (second, _) = try await h.create("Synthetic second", due: .allDay(reference.adding(days: -1)))
        let (today, run) = start(h)
        defer { run.cancel() }
        #expect(await eventually { today.buckets.all.count == 2 })

        let before = today.shownComputations
        for _ in 0..<3 {
            _ = (today.phase, today.badgeCount, today.tasks, today.dayOrderRows)
            for section in today.sections { _ = today.tasks(in: section.group) }
        }
        #expect(today.shownComputations - before <= 1)
        #expect(today.sections.map(\.group) == [.overdue, .today])
        #expect(today.tasks.map(\.id) == [second, first])
    }

    @Test("A new day moves the groups on")
    func dayChange() async throws {
        let changes = ManualDayChanges()
        let h = try await Harness(.sqlite, dayChanges: changes.signal)
        let (due, _) = try await h.create("Synthetic due today", due: .allDay(reference))
        let (tomorrow, _) = try await h.create("Synthetic due tomorrow", due: .allDay(reference.adding(days: 1)))
        let (today, run) = start(h)
        defer { run.cancel() }
        #expect(await eventually { ids(today) == [.today: [due]] })
        #expect(await eventually { changes.activeSubscriberCount >= 1 })

        h.clock.advance(by: 86_400)
        changes.fire()

        #expect(await eventually { ids(today) == [.overdue: [due], .today: [tomorrow]] }, "\(ids(today))")
        #expect(today.badgeCount == 2)
    }

    @Test("Another day start moves the groups to the account's day")
    func dayStartChange() async throws {
        let h = try await Harness(.sqlite)
        let (yesterday, _) = try await h.create("Synthetic due on the reference day", due: .allDay(reference))
        let (due, _) = try await h.create("Synthetic due the day after", due: .allDay(reference.adding(days: 1)))
        // 02:00 on the day after the reference date.
        let twoAM = try #require(
            calendar.date(byAdding: .hour, value: 26, to: calendar.startOfDay(for: Fixtures.referenceDate)))
        h.clock.advance(by: twoAM.timeIntervalSince(Fixtures.referenceDate))
        await h.repository.refresh()
        let (today, run) = start(h)
        defer { run.cancel() }
        #expect(await eventually { ids(today) == [.overdue: [yesterday], .today: [due]] }, "\(ids(today))")

        // With 04:30 it is still the reference day.
        h.server.write("user_prefs", "me", "day_start", .string("04:30"), ts: 5)
        await h.repository.refresh()

        #expect(await eventually { ids(today) == [.today: [yesterday]] }, "\(ids(today))")
        #expect(today.badgeCount == 1)
    }

    @Test("A changed task changes the groups")
    func taskChange() async throws {
        let h = try await Harness(.sqlite)
        let (first, _) = try await h.create("Synthetic first", due: .allDay(reference))
        let (today, run) = start(h)
        defer { run.cancel() }
        #expect(await eventually { ids(today) == [.today: [first]] })

        let (late, _) = try await h.create("Synthetic late", due: .allDay(reference.adding(days: -2)))
        #expect(await eventually { ids(today) == [.overdue: [late], .today: [first]] }, "\(ids(today))")

        let title = TaskChanges(title: .init(old: "Synthetic first", new: "Synthetic renamed"))
        try await h.repository.perform(.update(id: .generate(), taskID: first, changes: title))
        #expect(await eventually { today.sections.last?.tasks.first?.title == "Synthetic renamed" })
        #expect(today.buckets.today.first?.title == "Synthetic renamed")
    }

    // MARK: - Support

    private func start(_ h: Harness) -> (TodayModel, Task<Void, Never>) {
        let clock = h.clock
        let lists = TaskLists(repository: h.repository, now: { clock.now }, calendar: calendar)
        let today = lists.today
        return (today, Task { await today.run() })
    }

    private func ids(_ today: TodayModel) -> [TodayGroup: [TaskID]] {
        Dictionary(uniqueKeysWithValues: today.sections.map { ($0.group, $0.tasks.map(\.id)) })
    }

    /// Polls `predicate` until it holds, for at most 20 s (loaded CI Macs).
    private func eventually(_ predicate: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }
}
