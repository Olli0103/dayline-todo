import Foundation
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoWatchBridge

// Audit R7: the Watch made its complication forecast (a whole Today list per covered day,
// dictated tasks included, each row searching the whole queue) on every change of its queue,
// also for a resend or an ack that changes nothing the complications show. The Watch's
// changes are now indexed by task once, the forecast leaves dictated tasks out, and the
// publisher compares what a forecast is made of before it makes one.

/// The forecast as the Watch made it before R7: a whole Today list per day, from the queue.
private func referenceDays(_ snapshot: TodaySnapshot, _ queue: WatchCommandQueue, now: Date, calendar: Calendar)
    -> [WatchComplicationSnapshot.Day]
{
    typealias Forecast = WatchComplicationSnapshot
    let context = snapshot.dayContext(at: now, in: calendar)
    let today = context.today
    let covered = snapshot.coveredThrough ?? context.day(of: snapshot.generatedAt)
    let last = min(covered, today.adding(days: Forecast.maximumDayCount - 1))
    guard today <= last else { return [] }
    return (0...today.days(until: last)).compactMap { offset -> Forecast.Day? in
        let day = today.adding(days: offset)
        guard let moment = offset == 0 ? now : context.start(of: day) else { return nil }
        let content = WatchTodayContent(
            snapshot: snapshot.rebucketed(now: moment, calendar: calendar), queue: queue, now: moment,
            calendar: calendar)
        let open = (content.overdue + content.today + content.evening).filter { !$0.isCompleted }
        let items = open.map { row -> Forecast.Item in
            var dueAt: Date?
            if case let .today(at) = row.due { dueAt = at }
            return Forecast.Item(id: row.id, title: row.item.title, isOverdue: row.item.isOverdue, dueAt: dueAt)
        }
        let scheduled = items.filter { $0.dueAt != nil }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
        return Forecast.Day(
            day: day, openCount: open.count + content.hiddenCount, next: Array(items.prefix(Forecast.maximumNextCount)),
            scheduled: Array(scheduled.prefix(Forecast.maximumScheduledCount)))
    }
}

/// A Today from `tasks`, covering `days` days after the one it was made on.
private func snapshot(
    _ tasks: [TaskItem], at date: Date = Times.now, days: Int = TodayAhead.sharedDays, dayStart: Int? = nil,
    account: String = "account-a", number: Int = 1, calendar: Calendar = Times.calendar
) -> TodaySnapshot {
    let made = DayContext(at: date, calendar: calendar, dayStartMinutes: dayStart ?? 0).today
    var snapshot = TodaySnapshot(
        at: date, ahead: TodayAhead(tasks: tasks, through: made.adding(days: days)), calendar: calendar,
        dayStartMinutes: dayStart, accountKey: account)
    snapshot.order = TodaySnapshot.Order(series: "series-\(account)", number: number)
    return snapshot
}

/// The Watch's changes of every kind: completions and reopens of the snapshot's tasks, a
/// rejected one, one the snapshot applied, and dictations.
private func mixedQueue(dictations: Int = 6) -> WatchCommandQueue {
    var queue = ForecastWorkload(dictations: dictations).queue
    queue.enqueue(.uncomplete("bench-today-2", id: "reopen-2", issuedAt: Times.at(300)), now: Times.at(300))
    queue.enqueue(.complete("bench-today-7", id: "rejected-7", issuedAt: Times.at(301)), now: Times.at(301))
    queue.apply(.rejected("rejected-7", reason: "forbidden"), now: Times.at(302))
    queue.enqueue(.complete("bench-ahead-1-1", id: "ahead-1-1", issuedAt: Times.at(303)), now: Times.at(303))
    queue.enqueue(.complete("bench-dictated-1", id: "dictated-done", issuedAt: Times.at(304)), now: Times.at(304))
    return queue
}

@Suite("Watch: the changes by task (audit R7)")
struct WatchTaskIndexTests {
    @Test("The index says what the queue says of every task, for any applied set")
    func matchesQueue() {
        var queue = WatchCommandQueue()
        queue.enqueue(.complete("a", id: "c1"), now: Times.now)
        queue.enqueue(.uncomplete("a", id: "c2"), now: Times.now)
        queue.enqueue(.complete("a", id: "c3"), now: Times.now)
        queue.enqueue(.complete("b", id: "c4"), now: Times.now)
        queue.apply(.rejected("c4", reason: "forbidden"), now: Times.now)
        queue.enqueue(.complete("c", id: "c5"), now: Times.now)
        queue.enqueue(.complete("d", id: "c6"), now: Times.now)
        queue.enqueue(.uncomplete("d", id: "c7"), now: Times.now)
        queue.apply(.rejected("c7", reason: "forbidden"), now: Times.now)
        queue.enqueue(
            .createFromDictation(title: "Task e", taskID: "e", id: "c8", accountKey: "account-a"), now: Times.now)
        queue.enqueue(.uncomplete("f", id: "c9"), now: Times.now)
        queue.apply(.synced("c9"), now: Times.now)
        let tasks: [TaskID] = ["a", "b", "c", "d", "e", "f", "g"]

        for applied: Set<CommandID> in [[], ["c5"], ["c1", "c3"], ["c2", "c3", "c9"]] {
            let index = queue.index(applied: applied)
            for task in tasks {
                #expect(index.latestChange(for: task) == queue.latestChange(for: task), "\(task)")
                for base in [false, true] {
                    #expect(
                        index.isCompleted(task, base: base) == queue.isCompleted(task, base: base, applied: applied),
                        "\(task), base \(base), applied \(applied)")
                }
            }
        }
        #expect(queue.index().completions == ["a": true, "c": true, "d": true, "f": false])
    }
}

@Suite("Watch: what the complication forecast is made of (audit R7)")
struct WatchForecastInputsTests {
    /// After 11:00 on the reference day: 17:00, 23:59, 00:30 and 13:00 the next day, three days on.
    static let moments: [TimeInterval] = [0, 21_600, 46_740, 48_600, 93_600, 259_260]

    @Test("The forecast is the one made from whole Today lists, at any time of the day", arguments: moments)
    func matchesReference(offset: TimeInterval) {
        let queue = mixedQueue()
        var today = ForecastWorkload(dictations: 0).snapshot
        today.appliedCommandIDs = ["bench-complete-3"]
        let now = Times.at(offset)
        let made = WatchComplicationSnapshot(snapshot: today, queue: queue, now: now, calendar: Times.calendar)
        #expect(made.status == .ready)
        #expect(!made.days.isEmpty)
        #expect(made.days == referenceDays(today, queue, now: now, calendar: Times.calendar))
    }

    @Test("Also with a day start, and on the day the clocks go forward")
    func matchesReferenceAcrossClockChange() throws {
        let calendar = Times.calendar
        // Saturday 28 March 2026 in Berlin; the clocks go forward the next night.
        let saturday = CalendarDay(year: 2026, month: 3, day: 28)
        let morning = try #require(saturday.start(in: calendar)).addingTimeInterval(10 * 3_600)
        let tasks = (0..<4).flatMap { day in
            [
                Tasks.task("all-day-\(day)", due: .allDay(saturday.adding(days: day))),
                Tasks.task("at-two-\(day)", due: .floating(saturday.adding(days: day), hour: 2, minute: 30)),
                Tasks.task("at-nine-\(day)", due: .floating(saturday.adding(days: day), hour: 9)),
            ]
        }
        for dayStart in [nil, 270] {
            let today = snapshot(tasks, at: morning, days: 3, dayStart: dayStart)
            var queue = WatchCommandQueue()
            queue.enqueue(.complete("task-at-nine-1", id: "done"), now: morning)
            for hours in [0.0, 13.5, 14.5, 16.25, 18.5, 20, 38] {
                let now = morning.addingTimeInterval(hours * 3_600)
                let made = WatchComplicationSnapshot(snapshot: today, queue: queue, now: now, calendar: calendar)
                #expect(made.days == referenceDays(today, queue, now: now, calendar: calendar), "\(hours) h")
            }
        }
    }

    @Test("Dictations, resends and acks change nothing the forecast is made of; a completion does")
    func ignoresWhatComplicationsDoNotShow() {
        var workload = ForecastWorkload(dictations: 6)
        let calendar = Times.calendar
        func inputs(at now: Date = Times.now) -> WatchComplicationSnapshot.Inputs {
            .init(snapshot: workload.snapshot, queue: workload.queue, now: now, calendar: calendar)
        }
        let before = inputs()

        workload.queue.enqueue(
            .createFromDictation(
                title: "Another", taskID: "dictated-new", id: "dictation-new", accountKey: "bench-account"),
            now: Times.at(10))
        #expect(inputs() == before, "A dictated task is not on the complications")
        _ = workload.queue.delivery(now: Times.at(20), isPhoneReachable: true, force: true)
        #expect(inputs() == before, "A resend")
        workload.queue.apply(.synced("bench-dictation-0"), now: Times.at(30))
        workload.queue.apply(.synced("bench-complete-0"), now: Times.at(30))
        #expect(inputs() == before, "Acks: the completion still counts until the iPhone's snapshot applied it")
        workload.queue.enqueue(.complete("dictated-new", id: "done-dictated"), now: Times.at(40))
        #expect(inputs() == before, "A dictated task completed")

        workload.queue.enqueue(.complete("bench-today-1", id: "done-1"), now: Times.at(50))
        #expect(inputs() != before, "A task of the snapshot completed")
        #expect(inputs().completions["bench-today-1"] == true)
        let completed = inputs()
        workload.queue.enqueue(.uncomplete("bench-today-1", id: "undone-1"), now: Times.at(60))
        #expect(inputs() != completed, "Reopened on the Watch")
        workload.queue.enqueue(.complete("bench-ahead-3-2", id: "done-ahead"), now: Times.at(70))
        #expect(inputs().completions["bench-ahead-3-2"] == true, "A task of a day ahead counts too")
    }

    @Test("Equal inputs make an equal forecast, from midnight to midnight, with or without a day start")
    func equalInputsEqualForecast() throws {
        let calendar = Times.calendar
        let queue = mixedQueue()
        for dayStart in [nil, 270] {
            var today = ForecastWorkload(dictations: 0).snapshot
            today.dayStartMinutes = dayStart
            let midnight = try #require(Times.today.start(in: calendar))
            var previous: (inputs: WatchComplicationSnapshot.Inputs, made: WatchComplicationSnapshot)?
            var days: Set<CalendarDay> = []
            for step in 0..<(2 * 48) {
                let now = midnight.addingTimeInterval(Double(step) * 30 * 60)
                let inputs = WatchComplicationSnapshot.Inputs(
                    snapshot: today, queue: queue, now: now, calendar: calendar)
                let made = WatchComplicationSnapshot(inputs: inputs, now: now, calendar: calendar)
                #expect(made == WatchComplicationSnapshot(snapshot: today, queue: queue, now: now, calendar: calendar))
                if let previous, previous.inputs == inputs {
                    #expect(previous.made == made, "Skipped at \(now) would have been right")
                }
                previous = (inputs, made)
                days.insert(inputs.day)
            }
            #expect(days.count == (dayStart == nil ? 2 : 3), "The account's days in two calendar days")
        }
    }

    @Test("The inputs follow the account's day, not the clock: day start, clock set back, a new time zone")
    func dayNotClock() throws {
        let calendar = Times.calendar
        var today = ForecastWorkload(dictations: 0).snapshot
        today.dayStartMinutes = 270
        let queue = WatchCommandQueue()
        func inputs(_ now: Date, _ calendar: Calendar = Times.calendar) -> WatchComplicationSnapshot.Inputs {
            .init(snapshot: today, queue: queue, now: now, calendar: calendar)
        }
        let nextMidnight = try #require(Times.today.adding(days: 1).start(in: calendar))
        #expect(inputs(Times.now) == inputs(Times.at(60)), "A minute later")
        #expect(
            inputs(Times.now) == inputs(nextMidnight.addingTimeInterval(3 * 3_600)), "03:00 is before the day start")
        #expect(inputs(Times.now) != inputs(nextMidnight.addingTimeInterval(5 * 3_600)), "04:30 started the next day")
        #expect(inputs(Times.now) != inputs(Times.at(-86_400)), "The clock set back a day")
        #expect(inputs(Times.now).day == Times.today)

        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // 19:00 in Tokyo: the same day, but tasks due at a time are due at other instants.
        #expect(inputs(Times.now, tokyo).day == inputs(Times.now).day)
        #expect(inputs(Times.now, tokyo) != inputs(Times.now))
    }
}

/// A storage that counts its reads and writes and fails on demand.
private final class CountingStorage: WatchBridgeStorage {
    let base = InMemoryWatchBridgeStorage()
    private let counts = Mutex(0)

    var work: Int { counts.withLock { $0 } }

    func load() throws -> Data? {
        counts.withLock { $0 += 1 }
        return try base.load()
    }

    func save(_ data: Data) throws {
        counts.withLock { $0 += 1 }
        try base.save(data)
    }

    func setAside() throws { try base.setAside() }
    func setAsideNames() -> [String] { base.setAsideNames() }
    func setAsideDate(_ name: String) -> Date? { base.setAsideDate(name) }
    func loadSetAside(_ name: String) throws -> Data { try base.loadSetAside(name) }
    func removeSetAside(_ name: String) throws { try base.removeSetAside(name) }
}

@Suite("Watch: no forecast for unchanged inputs (audit R7)")
@MainActor
struct WatchForecastPublisherTests {
    private let storage = CountingStorage()
    private let file: WatchComplicationFile
    private let publisher: WatchComplicationPublisher
    /// The forecasts made and the reloads asked for.
    private let counts = Counts()

    @MainActor
    private final class Counts {
        var made = 0
        var reloads = 0
    }

    init() {
        file = WatchComplicationFile(storage: storage)
        let counts = counts
        publisher = WatchComplicationPublisher(file: file) { counts.reloads += 1 }
    }

    /// What `WatchComplicationWriter.update` does.
    @discardableResult
    private func update(
        _ snapshot: TodaySnapshot, _ queue: WatchCommandQueue, at now: Date, calendar: Calendar = Times.calendar
    ) -> WatchComplicationWrite {
        let inputs = WatchComplicationSnapshot.Inputs(snapshot: snapshot, queue: queue, now: now, calendar: calendar)
        return publisher.publish(inputs, now: now) {
            counts.made += 1
            return WatchComplicationSnapshot(inputs: inputs, now: now, calendar: calendar)
        }
    }

    private var titles: Set<String> {
        Set((file.read()?.days ?? []).flatMap { $0.next + $0.scheduled }.map(\.title))
    }

    @Test("Unchanged inputs: no forecast, no read, no write, no reload")
    func noWork() {
        var workload = ForecastWorkload(dictations: 6)
        #expect(update(workload.snapshot, workload.queue, at: Times.now) == .written)
        #expect(counts.made == 1 && counts.reloads == 1)
        let work = storage.work

        _ = workload.queue.delivery(now: Times.at(5), isPhoneReachable: true, force: true)
        workload.queue.apply(.synced("bench-dictation-1"), now: Times.at(6))
        workload.queue.enqueue(
            .createFromDictation(title: "More", id: "more", accountKey: "bench-account"), now: Times.at(7))
        for second in [5.0, 6, 7, 3_600] {
            #expect(update(workload.snapshot, workload.queue, at: Times.at(second)) == .unchanged)
        }
        #expect(counts.made == 1, "No forecast made")
        #expect(storage.work == work, "Neither read nor written")
        #expect(counts.reloads == 1)
    }

    @Test("A change on the Watch to the same iPhone snapshot is written; so is the next day")
    func sameSourceChange() throws {
        var queue = WatchCommandQueue()
        let today = snapshot([Tasks.today, Tasks.timed, Tasks.tomorrow])
        #expect(update(today, queue, at: Times.now) == .written)
        #expect(file.read()?.days.first?.openCount == 2)

        queue.enqueue(.complete(Tasks.today.id, id: "done"), now: Times.at(60))
        #expect(update(today, queue, at: Times.at(60)) == .written, "Same source, other completions")
        #expect(file.read()?.days.first?.openCount == 1)
        #expect(counts.made == 2 && counts.reloads == 2)

        // Reopened on the Watch: back to what was written first.
        queue.enqueue(.uncomplete(Tasks.today.id, id: "undone"), now: Times.at(120))
        #expect(update(today, queue, at: Times.at(120)) == .written)
        #expect(file.read()?.days.first?.openCount == 2)

        // The day turned without a new snapshot: yesterday's tasks overdue, tomorrow's joined.
        let nextDay = try #require(Times.today.adding(days: 1).start(in: Times.calendar)).addingTimeInterval(1_800)
        #expect(update(today, queue, at: nextDay) == .written)
        #expect(file.read()?.days.first?.day == Times.today.adding(days: 1))
        #expect(counts.made == 4)
    }

    @Test("A write that failed is tried again with the same inputs, and skipped only once it is done")
    func failedWriteRetried() {
        let queue = WatchCommandQueue()
        let today = snapshot([Tasks.today])
        storage.base.setSaveFailure(TestFailure.diskFull)
        #expect(update(today, queue, at: Times.now) == .failed)
        #expect(publisher.pending != nil)
        #expect(update(today, queue, at: Times.at(10)) == .failed, "Pending: made and tried again")
        #expect(counts.made == 2)

        storage.base.setSaveFailure(nil)
        #expect(update(today, queue, at: Times.at(20)) == .written)
        #expect(publisher.pending == nil)
        let work = storage.work
        #expect(update(today, queue, at: Times.at(30)) == .unchanged)
        #expect(counts.made == 3)
        #expect(storage.work == work)
    }

    @Test("A pending write settled by a retry settles its inputs too")
    func retrySettlesInputs() {
        let queue = WatchCommandQueue()
        let today = snapshot([Tasks.today])
        storage.base.setSaveFailure(TestFailure.diskFull)
        #expect(update(today, queue, at: Times.now) == .failed)
        storage.base.setSaveFailure(nil)
        #expect(publisher.retryPending(now: Times.at(10)) == .written)
        #expect(update(today, queue, at: Times.at(20)) == .unchanged)
        #expect(counts.made == 1)
    }

    @Test("After the sign-out, account A's late inputs are stale; account B's list follows")
    func accountSwitch() {
        let queue = WatchCommandQueue()
        let titleA = Tasks.task("of-a", due: .allDay(Times.today))
        let a = snapshot([titleA], account: "account-a", number: 1)
        #expect(update(a, queue, at: Times.now) == .written)
        #expect(titles.contains("Task of-a"))

        var signedOut = TodaySnapshot.signedOut(at: Times.at(60))
        signedOut.order = TodaySnapshot.Order(series: "series-account-a", number: 2)
        #expect(update(signedOut, queue, at: Times.at(60)) == .written)
        #expect(titles.isEmpty)

        // A's inputs as handed over before the sign-out, arriving late.
        #expect(update(a, queue, at: Times.now) == .stale)
        #expect(titles.isEmpty, "A's titles never come back")
        #expect(file.read()?.status == .signedOut)

        let b = snapshot([Tasks.today], at: Times.at(120), account: "account-b")
        #expect(update(b, queue, at: Times.at(120)) == .written)
        #expect(titles == ["Task today"])
    }

    @Test("A snapshot handed over made leaves no inputs: the next inputs are compared by their forecast")
    func madeThenInputs() {
        let queue = WatchCommandQueue()
        let today = snapshot([Tasks.today])
        let made = WatchComplicationSnapshot(snapshot: today, queue: queue, now: Times.now, calendar: Times.calendar)
        #expect(publisher.publish(made, now: Times.now) == .written)
        let work = storage.work
        #expect(update(today, queue, at: Times.at(10)) == .unchanged, "The same forecast")
        #expect(counts.made == 1)
        #expect(update(today, queue, at: Times.at(20)) == .unchanged)
        #expect(counts.made == 1, "Now its inputs are known")
        #expect(storage.work == work)
    }
}
