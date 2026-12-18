import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoWatch

// Audit G-20: the Watch app keeps what its complications and Smart Stack card show up to date
// (WatchComplicationWriter). What a complication snapshot holds, its timeline and the rule
// "only newer" are tested on Linux (OpenTodoWatchBridgeTests, WatchComplicationSnapshotTests);
// these tests cover when the Watch app writes and reloads.

/// A full disk, for writes that fail (audit 6).
private enum WriteFailure: Error {
    case diskFull
}

/// Counts the complication reloads the writer asks for.
@MainActor
private final class Reloads {
    var count = 0
}

@Suite("Watch complication writer")
@MainActor
struct WatchComplicationWriterTests {
    let clock = TestClock()
    let storage = InMemoryWatchBridgeStorage()
    private let reloads = Reloads()

    var file: WatchComplicationFile { WatchComplicationFile(storage: storage) }

    /// The fixture tasks as an account's Today and the week after it, as the iPhone sends them
    /// (not as its sample data).
    func accountSnapshot(at date: Date = referenceNow, order: TodaySnapshot.Order? = nil) -> TodaySnapshot {
        let data = Fixtures.sample(fixtureLanguage, now: date, calendar: referenceCalendar)
        let through = CalendarDay(date, in: referenceCalendar).adding(days: TodayAhead.sharedDays)
        var snapshot = TodaySnapshot(
            at: date, ahead: TodayAhead(tasks: data.tasks, through: through), calendar: referenceCalendar,
            accountKey: "watch-account")
        snapshot.order = order
        return snapshot
    }

    func makeModel(snapshot: TodaySnapshot = .none) -> (WatchTodayModel, RecordingLink) {
        let writer = WatchComplicationWriter(file: file, now: clock.closure) { [reloads] in reloads.count += 1 }
        let store = WatchTodayStore.inMemory(snapshot: snapshot, calendar: referenceCalendar, now: clock.closure)
        let link = RecordingLink()
        return (WatchTodayModel(store: store, link: link, complications: writer), link)
    }

    @Test("At launch without a snapshot the complications say to open the iPhone")
    func launch() {
        _ = makeModel()
        #expect(file.read()?.status == .waitingForPhone)
        #expect(reloads.count == 1)
    }

    @Test("A snapshot from the iPhone reaches the complications, which reload")
    func snapshotArrives() throws {
        let (model, link) = makeModel()
        link.receive(.snapshot(accountSnapshot()))
        let written = try #require(file.read())
        #expect(written.status == .ready)
        let today = try #require(written.days.first)
        #expect(today.day == CalendarDay(referenceNow, in: referenceCalendar))
        let open = (model.content.overdue + model.content.today + model.content.evening).filter { !$0.isCompleted }
        #expect(today.openCount == open.count + model.content.hiddenCount)
        #expect(today.next.map(\.id) == Array(open.prefix(3).map(\.id)))
        #expect(reloads.count == 2)
    }

    @Test("A task completed on the Watch leaves the complications at once")
    func completion() throws {
        let (model, link) = makeModel()
        link.receive(.snapshot(accountSnapshot()))
        let before = try #require(file.read()?.days.first?.openCount)
        model.complete(plumberID)
        let after = try #require(file.read()?.days.first)
        #expect(after.openCount == before - 1)
        #expect(!after.next.contains { $0.id == plumberID })
        #expect(reloads.count == 3)
    }

    @Test("The same Today again neither writes nor reloads")
    func unchanged() {
        let (model, link) = makeModel(snapshot: accountSnapshot())
        let count = reloads.count
        model.refresh()
        link.setPhoneReachable(false)
        link.setPhoneReachable(true)
        #expect(reloads.count == count)
    }

    @Test("A Watch app that starts with an older Today never rolls the complications back")
    func onlyNewer() throws {
        let newer = WatchComplicationSnapshot(
            snapshot: accountSnapshot(order: .init(series: "a", number: 8)), queue: WatchCommandQueue(),
            now: referenceNow, calendar: referenceCalendar)
        #expect(file.update(to: newer, now: referenceNow) == .written)
        _ = makeModel(snapshot: accountSnapshot(at: referenceNow.addingTimeInterval(-60), order: .init(series: "a", number: 7)))
        #expect(file.read() == newer)
        #expect(reloads.count == 0)
    }

    @Test("Signed out on the iPhone, the titles leave the complications")
    func signOut() {
        let (model, link) = makeModel(snapshot: accountSnapshot())
        link.receive(.snapshot(.signedOut(at: referenceNow.addingTimeInterval(60))))
        #expect(!model.acceptsChanges)
        #expect(file.read()?.status == .signedOut)
        #expect(file.read()?.days.isEmpty == true)
    }

    // MARK: - Audit 6: a sign-out whose write failed

    /// The iPhone's sign-out after ``accountSnapshot(at:order:)``: the same series, the next
    /// number, as the iPhone sends it.
    func signedOut(at date: Date = referenceNow.addingTimeInterval(60)) -> TodaySnapshot {
        var snapshot = TodaySnapshot.signedOut(at: date)
        snapshot.order = .init(series: "a", number: 2)
        return snapshot
    }

    /// The titles the complications and the Smart Stack would show.
    var titles: [String] {
        (file.read()?.days ?? []).flatMap { $0.next + $0.scheduled }.map(\.title)
    }

    @Test("The sign-out's write fails: written when the app becomes active, and only once")
    func signOutRetriedOnActivation() throws {
        let (model, link) = makeModel(snapshot: accountSnapshot(order: .init(series: "a", number: 1)))
        #expect(!titles.isEmpty)
        let launched = reloads.count

        storage.setSaveFailure(WriteFailure.diskFull)
        link.receive(.snapshot(signedOut()))
        #expect(!model.acceptsChanges)
        #expect(file.read()?.status == .ready, "A's titles are still in the file")
        #expect(reloads.count == launched)

        // Still failing while the app refreshes: still pending, nothing reloaded.
        model.refresh()
        #expect(file.read()?.status == .ready)
        #expect(reloads.count == launched)

        storage.setSaveFailure(nil)
        model.refresh()  // what the app does when it becomes active
        #expect(file.read()?.status == .signedOut)
        #expect(titles.isEmpty)
        #expect(reloads.count == launched + 1, "the timeline and the Smart Stack read the file again")

        model.refresh()
        link.setPhoneReachable(false)
        link.setPhoneReachable(true)
        #expect(reloads.count == launched + 1, "nothing left to do")
    }

    @Test("Exactly the same sign-out delivered again writes what failed before")
    func signOutRedelivered() {
        let (model, link) = makeModel(snapshot: accountSnapshot(order: .init(series: "a", number: 1)))
        storage.setSaveFailure(WriteFailure.diskFull)
        link.receive(.snapshot(signedOut()))
        #expect(!model.acceptsChanges)
        #expect(file.read()?.status == .ready)
        storage.setSaveFailure(nil)
        let count = reloads.count
        link.receive(.snapshot(signedOut()))
        #expect(file.read()?.status == .signedOut)
        #expect(reloads.count == count + 1)
        link.receive(.snapshot(signedOut()))
        #expect(reloads.count == count + 1, "a third time: no work")
    }

    @Test("A's snapshot arriving after the sign-out never brings its titles back")
    func lateSnapshotAfterSignOut() {
        let (model, link) = makeModel(snapshot: accountSnapshot(order: .init(series: "a", number: 1)))
        storage.setSaveFailure(WriteFailure.diskFull)
        link.receive(.snapshot(signedOut()))
        // A late A, before and after the storage recovered.
        let lateA = accountSnapshot(at: referenceNow.addingTimeInterval(30), order: .init(series: "a", number: 1))
        link.receive(.snapshot(lateA))
        storage.setSaveFailure(nil)
        link.receive(.snapshot(lateA))
        #expect(!model.acceptsChanges)
        #expect(file.read()?.status == .signedOut)
        #expect(titles.isEmpty)
    }

    @Test("Signed out, then another account: its Today replaces the pending sign-out")
    func switchAccountWhilePending() throws {
        let (model, link) = makeModel(snapshot: accountSnapshot(order: .init(series: "a", number: 1)))
        storage.setSaveFailure(WriteFailure.diskFull)
        link.receive(.snapshot(signedOut()))
        var accountB = accountSnapshot(at: referenceNow.addingTimeInterval(120), order: .init(series: "b", number: 1))
        accountB.accountKey = "account-b"
        link.receive(.snapshot(accountB))
        storage.setSaveFailure(nil)
        model.refresh()
        let written = try #require(file.read())
        #expect(written.status == .ready)
        #expect(written.source.order == .init(series: "b", number: 1))
    }

    @Test("A restart retries what the last run could not write")
    func restartAfterFailedSignOut() {
        let store = WatchTodayStore.inMemory(
            snapshot: accountSnapshot(order: .init(series: "a", number: 1)), calendar: referenceCalendar,
            now: clock.closure)
        let first = WatchComplicationWriter(file: file, now: clock.closure) { [reloads] in reloads.count += 1 }
        let link = RecordingLink()
        let model = WatchTodayModel(store: store, link: link, complications: first)
        storage.setSaveFailure(WriteFailure.diskFull)
        link.receive(.snapshot(signedOut()))
        #expect(!model.acceptsChanges)
        #expect(file.read()?.status == .ready)

        // The next launch: the store kept the sign-out, the complication file did not.
        storage.setSaveFailure(nil)
        let relaunched = WatchTodayStore.inMemory(
            snapshot: store.snapshot, calendar: referenceCalendar, now: clock.closure)
        let next = WatchComplicationWriter(file: file, now: clock.closure) { [reloads] in reloads.count += 1 }
        _ = WatchTodayModel(store: relaunched, link: RecordingLink(), complications: next)
        #expect(file.read()?.status == .signedOut)
        #expect(titles.isEmpty)
    }

    @Test("The iPhone's sample data never reaches the complications")
    func sampleData() {
        let (model, _) = makeModel(snapshot: fixtureSnapshot())
        #expect(!model.content.today.isEmpty)
        #expect(file.read()?.status == .demo)
        #expect(file.read()?.days.isEmpty == true)
    }

    @Test("When the day turns, the complications start from the new day")
    func newDay() throws {
        let (model, _) = makeModel(snapshot: accountSnapshot())
        let count = reloads.count
        clock.advance(by: 24 * 3_600)
        model.refresh()
        let first = try #require(file.read()?.days.first)
        #expect(first.day == CalendarDay(referenceNow, in: referenceCalendar).adding(days: 1))
        #expect(reloads.count == count + 1)
    }
}
