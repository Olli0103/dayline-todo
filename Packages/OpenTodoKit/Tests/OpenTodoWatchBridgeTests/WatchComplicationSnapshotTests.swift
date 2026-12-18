import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Audit G-20: the Watch's data complications, its Smart Stack card and what the Watch app
// leaves for them in its App Group (`WatchComplicationSnapshot`).

private let accountKey = "complication-account"

/// Wednesday's Today (overdue, all day, 15:00) and the week after it: Thursday's task, and
/// one due on Friday at 09:00.
private func week() -> TodayAhead {
    TodayAhead(
        tasks: [
            Tasks.overdue, Tasks.today, Tasks.timed, Tasks.tomorrow,
            Tasks.task("friday", due: .floating(Times.today.adding(days: 2), hour: 9)),
        ],
        through: Times.today.adding(days: TodayAhead.sharedDays))
}

private func snapshot(
    at date: Date = Times.now, dayStartMinutes: Int? = nil, key: String? = accountKey,
    order: TodaySnapshot.Order? = nil
) -> TodaySnapshot {
    var snapshot = TodaySnapshot(
        at: date, ahead: week(), calendar: Times.calendar, dayStartMinutes: dayStartMinutes, accountKey: key)
    snapshot.order = order
    return snapshot
}

private func complication(
    _ snapshot: TodaySnapshot, queue: WatchCommandQueue = WatchCommandQueue(), now: Date = Times.now
) -> WatchComplicationSnapshot {
    WatchComplicationSnapshot(snapshot: snapshot, queue: queue, now: now, calendar: Times.calendar)
}

/// A wall-clock time in Berlin in March 2026.
private func berlin(day: Int, hour: Int, minute: Int = 0) -> Date {
    Times.calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
}

private func shownDay(_ display: WatchComplicationSnapshot.Display?) -> WatchComplicationSnapshot.Day? {
    if case let .day(day) = display { return day }
    return nil
}

@Suite("Complication: what it shows")
struct WatchComplicationContentTests {
    @Test("Today's open tasks: the count, the next ones in the Watch's order, the timed one's time")
    func today() throws {
        let day = try #require(complication(snapshot()).days.first)
        #expect(day.day == Times.today)
        #expect(day.openCount == 3)
        #expect(day.next.map(\.id) == [Tasks.overdue.id, Tasks.today.id, Tasks.timed.id])
        #expect(day.next.map(\.isOverdue) == [true, false, false])
        #expect(day.next.map(\.title) == ["Task overdue", "Task today", "Task timed"])
        #expect(day.scheduled.map(\.id) == [Tasks.timed.id])
        #expect(day.scheduled.first?.dueAt == berlin(day: 11, hour: 15))
    }

    @Test("At most three next tasks; the count includes those the iPhone left out for size")
    func limits() throws {
        let items = (1...5).map {
            TodaySnapshot.Item(id: TaskID("task-\($0)"), title: "Task \($0)", due: .allDay(Times.today), isOverdue: false)
        }
        let large = TodaySnapshot(generatedAt: Times.now, items: items, totalCount: 9, accountKey: accountKey)
        let day = try #require(complication(large).days.first)
        #expect(day.openCount == 9)
        #expect(day.next.map(\.id.rawValue) == ["task-1", "task-2", "task-3"])
        #expect(WatchComplicationSnapshot.maximumNextCount == 3)
    }

    @Test("A task completed on the Watch leaves the count and the titles at once")
    @MainActor
    func completedOnWatch() throws {
        let store = WatchTodayStore.inMemory(snapshot: snapshot(), calendar: Times.calendar, now: { Times.now })
        #expect(store.complete(Tasks.today.id))
        let day = try #require(complication(store.snapshot, queue: store.queue).days.first)
        #expect(day.openCount == 2)
        #expect(!day.next.contains { $0.id == Tasks.today.id })
        // Undone on the Watch: back again.
        #expect(store.uncomplete(Tasks.today.id))
        #expect(complication(store.snapshot, queue: store.queue).days.first?.openCount == 3)
    }

    @Test("Tasks completed on the iPhone and tasks for later days are not counted")
    func onlyOpenToday() throws {
        var done = TodaySnapshot.Item(Tasks.today, isOverdue: false)
        done.isCompleted = true
        done.completedAt = Times.at(-600)
        let today = TodaySnapshot(
            generatedAt: Times.now, items: [TodaySnapshot.Item(Tasks.timed, isOverdue: false), done],
            accountKey: accountKey)
        let day = try #require(complication(today).days.first)
        #expect(day.openCount == 1)
        #expect(day.next.map(\.id) == [Tasks.timed.id])
    }

    @Test(
        "Signed out, the iPhone's sample data and no Today yet: an empty state, and no title is kept",
        arguments: [
            (TodaySnapshot.signedOut(at: Times.now), WatchComplicationSnapshot.Status.signedOut),
            (snapshot(key: TodaySnapshot.fixturesAccountKey), .demo),
            (TodaySnapshot.none, .waitingForPhone),
        ])
    func emptyStates(_ source: TodaySnapshot, _ status: WatchComplicationSnapshot.Status) {
        let complication = complication(source)
        #expect(complication.status == status)
        #expect(complication.days.isEmpty)
        let expected: WatchComplicationSnapshot.Display = status == .waitingForPhone ? .openPhone : .signIn
        #expect(complication.display(at: Times.now, calendar: Times.calendar) == expected)
        #expect(complication.entries(now: Times.now, calendar: Times.calendar).map(\.display) == [expected])
        #expect(complication.relevantTasks(now: Times.now, calendar: Times.calendar).isEmpty)
    }

    @Test("The file says what it is made from, and decodes again")
    func roundTrip() throws {
        let order = TodaySnapshot.Order(series: "series", number: 7)
        let made = complication(snapshot(dayStartMinutes: 270, order: order))
        #expect(made.version == WatchComplicationSnapshot.schemaVersion)
        #expect(made.source == WatchComplicationSnapshot.Source(generatedAt: Times.now, order: order))
        #expect(made.dayStartMinutes == 270)
        let data = try WatchMessageCoder.encode(made)
        #expect(try WatchMessageCoder.decode(WatchComplicationSnapshot.self, from: data) == made)
    }
}

@Suite("Complication: the timeline turns at the account's day start")
struct WatchComplicationTimelineTests {
    @Test("An entry now and one at each later day start; the last says to open the iPhone")
    func dayStart() throws {
        let made = complication(snapshot(dayStartMinutes: 270))
        let entries = made.entries(now: Times.now, calendar: Times.calendar)
        // Today and the six days after it, then the first day the snapshot does not cover.
        #expect(entries.count == 8)
        #expect(entries[0].date == Times.now)
        #expect(entries[1].date == berlin(day: 12, hour: 4, minute: 30))
        #expect(entries[2].date == berlin(day: 13, hour: 4, minute: 30))
        #expect(entries[7].date == berlin(day: 18, hour: 4, minute: 30))
        #expect(entries[7].display == .openPhone)

        let wednesday = try #require(shownDay(entries[0].display))
        let thursday = try #require(shownDay(entries[1].display))
        #expect(wednesday.day == Times.today)
        #expect(thursday.day == Times.today.adding(days: 1))
        // Yesterday's tasks are overdue now and still open; Thursday's joins.
        #expect(thursday.openCount == 4)
        #expect(thursday.next.map(\.isOverdue) == [true, true, true])
        #expect(thursday.next.map(\.id) == [Tasks.overdue.id, Tasks.today.id, Tasks.timed.id])
        // Wednesday's 15:00 is no longer due on a day of its own.
        #expect(thursday.scheduled.isEmpty)
        let friday = try #require(shownDay(entries[2].display))
        #expect(friday.scheduled.map(\.dueAt) == [berlin(day: 13, hour: 9)])
    }

    @Test("Before the day start the night still belongs to the day before")
    func night() throws {
        let made = complication(snapshot(dayStartMinutes: 270))
        let late = try #require(shownDay(made.display(at: berlin(day: 12, hour: 4, minute: 29), calendar: Times.calendar)))
        #expect(late.day == Times.today)
        let early = try #require(shownDay(made.display(at: berlin(day: 12, hour: 4, minute: 30), calendar: Times.calendar)))
        #expect(early.day == Times.today.adding(days: 1))
    }

    @Test("A snapshot with a new day start from the iPhone moves the timeline and the night with it")
    func dayStartChange() throws {
        let night = berlin(day: 12, hour: 2)
        let before = complication(snapshot())
        #expect(before.entries(now: Times.now, calendar: Times.calendar)[1].date == berlin(day: 12, hour: 0))
        let thursday = try #require(shownDay(before.display(at: night, calendar: Times.calendar)))
        #expect(thursday.day == Times.today.adding(days: 1))

        // The iPhone synced a 04:00 day start and sent the same Today with it.
        let after = complication(snapshot(dayStartMinutes: 4 * 60))
        #expect(after.dayStartMinutes == 4 * 60)
        #expect(after.entries(now: Times.now, calendar: Times.calendar)[1].date == berlin(day: 12, hour: 4))
        let wednesday = try #require(shownDay(after.display(at: night, calendar: Times.calendar)))
        #expect(wednesday.day == Times.today)
    }

    @Test("Without a day start from the iPhone the day turns at midnight")
    func midnight() {
        let entries = complication(snapshot()).entries(now: Times.now, calendar: Times.calendar)
        #expect(entries[1].date == berlin(day: 12, hour: 0))
    }

    @Test("A timeline made later starts with its own moment, not with a day that is over")
    func later() throws {
        let made = complication(snapshot(dayStartMinutes: 270))
        let friday = berlin(day: 13, hour: 10)
        let entries = made.entries(now: friday, calendar: Times.calendar)
        #expect(entries.first?.date == friday)
        #expect(try #require(shownDay(entries.first?.display)).day == Times.today.adding(days: 2))
        #expect(entries.dropFirst().first?.date == berlin(day: 14, hour: 4, minute: 30))
    }

    @Test("An iPhone app that sends only today: the next day start says to open the iPhone")
    func onlyToday() {
        let legacy = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: accountKey)
        let entries = complication(legacy).entries(now: Times.now, calendar: Times.calendar)
        #expect(entries.map(\.date) == [Times.now, berlin(day: 12, hour: 0)])
        #expect(entries.last?.display == .openPhone)
    }

    @Test("Data too old for today shows the empty state at once")
    func outdated() {
        let made = complication(snapshot())
        let later = berlin(day: 20, hour: 9)
        #expect(made.entries(now: later, calendar: Times.calendar).map(\.display) == [.openPhone])
    }

    @Test("A clock set back before the snapshot's day shows its first day")
    func clockBack() throws {
        let made = complication(snapshot())
        let before = berlin(day: 10, hour: 9)
        #expect(try #require(shownDay(made.display(at: before, calendar: Times.calendar))).day == Times.today)
    }
}

@Suite("Complication: the Watch app writes only what is newer")
struct WatchComplicationFileTests {
    private func file(_ storage: InMemoryWatchBridgeStorage = InMemoryWatchBridgeStorage()) -> WatchComplicationFile {
        WatchComplicationFile(storage: storage)
    }

    @Test("The first snapshot is written; the same again is not")
    func first() {
        let file = file()
        let made = complication(snapshot())
        #expect(file.read() == nil)
        #expect(file.update(to: made, now: Times.now) == .written)
        #expect(file.read() == made)
        #expect(file.update(to: made, now: Times.now) == .unchanged)
    }

    @Test("The same iPhone snapshot with the Watch's own change is written")
    @MainActor
    func sameSource() {
        let file = file()
        let store = WatchTodayStore.inMemory(snapshot: snapshot(), calendar: Times.calendar, now: { Times.now })
        #expect(file.update(to: complication(store.snapshot, queue: store.queue), now: Times.now) == .written)
        #expect(store.complete(Tasks.timed.id))
        let changed = complication(store.snapshot, queue: store.queue)
        #expect(file.update(to: changed, now: Times.now) == .written)
        #expect(file.read()?.days.first?.openCount == 2)
    }

    @Test("A lower number of the same series never replaces a higher one, whatever the clocks said")
    func sameSeries() {
        let file = file()
        let newer = complication(snapshot(at: Times.at(-60), order: .init(series: "a", number: 5)))
        let older = complication(snapshot(at: Times.now, order: .init(series: "a", number: 4)))
        #expect(file.update(to: newer, now: Times.now) == .written)
        #expect(file.update(to: older, now: Times.now) == .stale)
        #expect(file.read() == newer)
        let next = complication(snapshot(at: Times.at(-120), order: .init(series: "a", number: 6)))
        #expect(file.update(to: next, now: Times.now) == .written)
    }

    @Test("Another series replaces it only when built no earlier by the iPhone's clock")
    func otherSeries() {
        let file = file()
        let held = complication(snapshot(at: Times.now, order: .init(series: "a", number: 9)))
        #expect(file.update(to: held, now: Times.now) == .written)
        let replayed = complication(snapshot(at: Times.at(-3_600), order: .init(series: "b", number: 1)))
        #expect(file.update(to: replayed, now: Times.now) == .stale)
        let fresh = complication(snapshot(at: Times.at(60), order: .init(series: "b", number: 2)))
        #expect(file.update(to: fresh, now: Times.at(60)) == .written)
        #expect(file.read() == fresh)
    }

    @Test("A store that lost its snapshot does not blank a complication that has one")
    func placeholder() {
        let file = file()
        let held = complication(snapshot())
        #expect(file.update(to: held, now: Times.now) == .written)
        #expect(file.update(to: complication(.none), now: Times.now) == .stale)
        #expect(file.read() == held)
    }

    @Test("Signing out on the iPhone replaces the titles with the empty state")
    func signOut() {
        let file = file()
        #expect(file.update(to: complication(snapshot()), now: Times.now) == .written)
        #expect(file.update(to: complication(.signedOut(at: Times.at(60))), now: Times.at(60)) == .written)
        #expect(file.read()?.status == .signedOut)
        #expect(file.read()?.days.isEmpty == true)
    }

    @Test("A damaged file or one of another version is replaced and reads as nothing")
    func damaged() throws {
        let storage = InMemoryWatchBridgeStorage(data: Data("{".utf8))
        let file = file(storage)
        #expect(file.read() == nil)
        var other = complication(snapshot())
        other.version = WatchComplicationSnapshot.schemaVersion + 1
        try storage.save(try WatchMessageCoder.encode(other))
        #expect(file.read() == nil)
        #expect(file.update(to: complication(snapshot()), now: Times.now) == .written)
        #expect(file.read()?.version == WatchComplicationSnapshot.schemaVersion)
    }

    @Test("A failed save is reported as failed, not as unchanged (audit 6)")
    func saveFailure() {
        let storage = InMemoryWatchBridgeStorage()
        let file = file(storage)
        #expect(file.update(to: complication(snapshot()), now: Times.now) == .written)
        storage.setSaveFailure(TestFailure.diskFull)
        let signedOut = complication(.signedOut(at: Times.at(60)))
        #expect(file.update(to: signedOut, now: Times.at(60)) == .failed)
        #expect(file.read()?.status == .ready, "the file still holds what it held")
        #expect(file.update(to: complication(snapshot()), now: Times.at(60)) == .unchanged)
        storage.setSaveFailure(nil)
        #expect(file.update(to: signedOut, now: Times.at(60)) == .written)
    }

    @Test("A file that cannot be read: only a snapshot without an account's tasks goes over it (audit 6)")
    func unreadable() {
        let storage = InMemoryWatchBridgeStorage()
        let file = file(storage)
        #expect(file.update(to: complication(snapshot()), now: Times.now) == .written)
        storage.setLoadFailure(TestFailure.diskFull)
        #expect(file.read() == nil, "the complications show the empty state, no title")
        // It may hold something newer: a Today with titles, or one waiting for the iPhone, waits.
        #expect(file.update(to: complication(snapshot(at: Times.at(30))), now: Times.at(30)) == .failed)
        #expect(file.update(to: complication(.none), now: Times.at(30)) == .failed)
        // Signed out, or the iPhone's sample data, shows no one's task: written.
        #expect(file.update(to: complication(.signedOut(at: Times.at(60))), now: Times.at(60)) == .written)
        storage.setLoadFailure(nil)
        #expect(file.read()?.status == .signedOut)
        #expect(file.read()?.days.isEmpty == true)
    }
}

@Suite("Complication: the Smart Stack's tasks due at a time")
struct WatchComplicationRelevanceTests {
    @Test("Each open task due at a time is relevant from half an hour before to half an hour after")
    func intervals() throws {
        let relevant = complication(snapshot(dayStartMinutes: 270)).relevantTasks(
            now: Times.now, calendar: Times.calendar)
        #expect(relevant.map(\.item.id) == [Tasks.timed.id, "task-friday"])
        let first = try #require(relevant.first)
        #expect(first.dueAt == berlin(day: 11, hour: 15))
        #expect(first.interval == DateInterval(start: berlin(day: 11, hour: 14, minute: 30), end: berlin(day: 11, hour: 15, minute: 30)))
    }

    @Test("Past ones and ones completed on the Watch are left out")
    @MainActor
    func leftOut() {
        let made = complication(snapshot())
        let evening = berlin(day: 11, hour: 15, minute: 31)
        #expect(made.relevantTasks(now: evening, calendar: Times.calendar).map(\.item.id) == ["task-friday"])
        let store = WatchTodayStore.inMemory(snapshot: snapshot(), calendar: Times.calendar, now: { Times.now })
        #expect(store.complete(Tasks.timed.id))
        let completed = complication(store.snapshot, queue: store.queue)
        #expect(completed.relevantTasks(now: Times.now, calendar: Times.calendar).map(\.item.id) == ["task-friday"])
    }

    @Test("A card finds its task again by ID and time, and nothing once it is done or moved")
    func lookup() throws {
        let made = complication(snapshot())
        let item = try #require(made.scheduledItem(id: Tasks.timed.id, dueAt: berlin(day: 11, hour: 15)))
        #expect(item.title == "Task timed")
        #expect(made.scheduledItem(id: Tasks.timed.id, dueAt: berlin(day: 11, hour: 16)) == nil)
        #expect(made.scheduledItem(id: "task-unknown", dueAt: berlin(day: 11, hour: 15)) == nil)
    }
}
