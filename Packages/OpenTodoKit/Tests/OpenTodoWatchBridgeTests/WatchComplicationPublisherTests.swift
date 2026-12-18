import Foundation
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoWatchBridge

// Audit 6 on the Watch: a sign-out whose complication write failed must not leave the
// account's titles in the complications and the Smart Stack. The Watch app's writer hands its
// snapshots to WatchComplicationPublisher; these tests cover what the publisher writes, retries,
// drops and reloads. The Watch app's side (when it retries) is in
// Tests/OpenTodoWatchTests/WatchComplicationWriterTests.swift.

/// A storage that counts its reads and writes, so a test can tell "no work" from "work that
/// found nothing to do", and that fails on demand like ``InMemoryWatchBridgeStorage``.
private final class CountingStorage: WatchBridgeStorage {
    let base = InMemoryWatchBridgeStorage()
    private let counts = Mutex((loads: 0, saves: 0))

    var loads: Int { counts.withLock { $0.loads } }
    var saves: Int { counts.withLock { $0.saves } }
    /// Reads and writes so far.
    var work: Int { counts.withLock { $0.loads + $0.saves } }

    func load() throws -> Data? {
        counts.withLock { $0.loads += 1 }
        return try base.load()
    }

    func save(_ data: Data) throws {
        counts.withLock { $0.saves += 1 }
        try base.save(data)
    }

    func setAside() throws { try base.setAside() }
    func setAsideNames() -> [String] { base.setAsideNames() }
    func setAsideDate(_ name: String) -> Date? { base.setAsideDate(name) }
    func loadSetAside(_ name: String) throws -> Data { try base.loadSetAside(name) }
    func removeSetAside(_ name: String) throws { try base.removeSetAside(name) }
}

/// Counts the reloads the publisher asks for.
@MainActor
private final class Reloads {
    var count = 0
}

/// Account A's title that must not survive its sign-out.
private let titleA = "Account A secret"
private let taskA = TaskID("task-a")
/// When A's task is due: 15:00 in Berlin on the reference day.
private let dueA = Times.at(4 * 3_600)

/// A's Today: one task due at 15:00 (a Smart Stack card) with ``titleA``.
private func snapshotA(number: Int = 1, at date: Date = Times.now) -> TodaySnapshot {
    let task = TaskItem(
        id: taskA, title: titleA, due: .floating(Times.today, hour: 15), completedAt: nil, createdAt: Times.at(-86_400))
    var snapshot = TodaySnapshot(
        at: date, ahead: TodayAhead(tasks: [task], through: Times.today.adding(days: TodayAhead.sharedDays)),
        calendar: Times.calendar, accountKey: "account-a")
    snapshot.order = TodaySnapshot.Order(series: "series-a", number: number)
    return snapshot
}

/// The iPhone signed out of A: the same series, the next number (as `PhoneWatchAccountLink`).
private func signedOut(number: Int = 2, at date: Date = Times.at(60)) -> TodaySnapshot {
    var snapshot = TodaySnapshot.signedOut(at: date)
    snapshot.order = TodaySnapshot.Order(series: "series-a", number: number)
    return snapshot
}

/// Account B's Today: a new series, built later.
private func snapshotB(at date: Date = Times.at(120)) -> TodaySnapshot {
    var snapshot = TodaySnapshot(
        at: date, ahead: TodayAhead(tasks: [Tasks.today], through: Times.today.adding(days: TodayAhead.sharedDays)),
        calendar: Times.calendar, accountKey: "account-b")
    snapshot.order = TodaySnapshot.Order(series: "series-b", number: 1)
    return snapshot
}

private func made(_ snapshot: TodaySnapshot, now: Date = Times.now) -> WatchComplicationSnapshot {
    WatchComplicationSnapshot(snapshot: snapshot, queue: WatchCommandQueue(), now: now, calendar: Times.calendar)
}

/// Every title the file would show on any of its days, on the face or in the Smart Stack.
private func titles(in file: WatchComplicationFile) -> Set<String> {
    guard let stored = file.read() else { return [] }
    return Set(stored.days.flatMap { $0.next + $0.scheduled }.map(\.title))
}

@Suite("Complication: a failed write is written later, never forgotten (audit 6)")
@MainActor
struct WatchComplicationPublisherTests {
    private let storage = CountingStorage()
    private let reloads = Reloads()

    private var file: WatchComplicationFile { WatchComplicationFile(storage: storage) }

    private func publisher(on storage: (any WatchBridgeStorage)? = nil) -> WatchComplicationPublisher {
        WatchComplicationPublisher(file: WatchComplicationFile(storage: storage ?? self.storage)) { [reloads] in
            reloads.count += 1
        }
    }

    @Test("Snapshot A, the sign-out's write fails, the same sign-out again: written; a third time: no work")
    func identicalRetry() throws {
        let publisher = publisher()
        #expect(publisher.publish(made(snapshotA()), now: Times.now) == .written)
        #expect(titles(in: file).contains(titleA))
        #expect(file.read()?.scheduledItem(id: taskA, dueAt: dueA)?.title == titleA, "a Smart Stack card of A")
        #expect(reloads.count == 1)

        storage.base.setSaveFailure(TestFailure.diskFull)
        #expect(publisher.publish(made(signedOut()), now: Times.at(60)) == .failed)
        #expect(publisher.pending == made(signedOut()))
        #expect(titles(in: file).contains(titleA), "the file still holds A: nothing may count as done")
        #expect(reloads.count == 1, "nothing changed to reload")

        storage.base.setSaveFailure(nil)
        #expect(publisher.publish(made(signedOut()), now: Times.at(60)) == .written)
        #expect(publisher.pending == nil)
        #expect(file.read()?.status == .signedOut)
        #expect(titles(in: file).isEmpty)
        #expect(file.read()?.relevantTasks(now: Times.now, calendar: Times.calendar).isEmpty == true)
        #expect(file.read()?.scheduledItem(id: taskA, dueAt: dueA) == nil, "A's card finds nothing")
        #expect(reloads.count == 2, "the timeline and the Smart Stack read the file again")

        let work = storage.work
        #expect(publisher.publish(made(signedOut()), now: Times.at(90)) == .unchanged)
        #expect(publisher.retryPending(now: Times.at(90)) == nil)
        #expect(storage.work == work, "neither read nor written")
        #expect(reloads.count == 2)
    }

    @Test("The pending write is tried again on its own (the app becoming active), then nothing is left")
    func retryPending() {
        let publisher = publisher()
        publisher.publish(made(snapshotA()), now: Times.now)
        storage.base.setSaveFailure(TestFailure.diskFull)
        publisher.publish(made(signedOut()), now: Times.at(60))
        #expect(publisher.retryPending(now: Times.at(70)) == .failed, "still failing: still pending")
        #expect(publisher.pending != nil)

        storage.base.setSaveFailure(nil)
        #expect(publisher.retryPending(now: Times.at(80)) == .written)
        #expect(file.read()?.status == .signedOut)
        #expect(reloads.count == 2)
        let work = storage.work
        #expect(publisher.retryPending(now: Times.at(90)) == nil)
        #expect(storage.work == work)
    }

    @Test(
        "A late snapshot A never brings A's titles back, whether the sign-out is written or pending",
        arguments: [false, true])
    func lateSnapshotA(signOutFails: Bool) {
        let publisher = publisher()
        publisher.publish(made(snapshotA()), now: Times.now)
        storage.base.setSaveFailure(signOutFails ? TestFailure.diskFull : nil)
        publisher.publish(made(signedOut()), now: Times.at(60))
        storage.base.setSaveFailure(nil)
        let (work, reloaded) = (storage.work, reloads.count)

        // A's snapshot again (a queued message, the application context replayed), also with a
        // later clock: the sign-out is the newer generation.
        #expect(publisher.publish(made(snapshotA(number: 1, at: Times.at(30))), now: Times.at(90)) == .stale)
        #expect(storage.work == work, "dropped without touching the file")
        #expect(reloads.count == reloaded)
        #expect(publisher.pending == (signOutFails ? made(signedOut()) : nil), "the sign-out stays pending")

        publisher.retryPending(now: Times.at(100))
        #expect(file.read()?.status == .signedOut)
        #expect(!titles(in: file).contains(titleA))
        #expect(publisher.publish(made(snapshotA()), now: Times.at(110)) == .stale)
        #expect(!titles(in: file).contains(titleA))
    }

    @Test("After a restart a late snapshot A finds the sign-out in the file and is dropped")
    func lateSnapshotAfterRestart() {
        publisher().publish(made(snapshotA()), now: Times.now)
        publisher().publish(made(signedOut()), now: Times.at(60))
        let restarted = publisher()
        let reloaded = reloads.count
        #expect(restarted.publish(made(snapshotA()), now: Times.at(90)) == .stale)
        #expect(file.read()?.status == .signedOut)
        #expect(reloads.count == reloaded)
        // And it is settled: the same again does no work.
        let work = storage.work
        #expect(restarted.publish(made(snapshotA()), now: Times.at(90)) == .unchanged)
        #expect(storage.work == work)
    }

    @Test("A restart retries the sign-out the last run could not write")
    func restart() {
        let first = publisher()
        first.publish(made(snapshotA()), now: Times.now)
        storage.base.setSaveFailure(TestFailure.diskFull)
        #expect(first.publish(made(signedOut()), now: Times.at(60)) == .failed)

        // The app stops; the store kept the sign-out; the next launch publishes it.
        storage.base.setSaveFailure(nil)
        let next = publisher()
        let reloaded = reloads.count
        #expect(next.publish(made(signedOut(), now: Times.at(600)), now: Times.at(600)) == .written)
        #expect(titles(in: file).isEmpty)
        #expect(reloads.count == reloaded + 1)
    }

    @Test("Switching from A to B while writes fail: only B is written, the older sign-out is dropped")
    func switchToB() {
        let publisher = publisher()
        publisher.publish(made(snapshotA()), now: Times.now)
        storage.base.setSaveFailure(TestFailure.diskFull)
        #expect(publisher.publish(made(signedOut()), now: Times.at(60)) == .failed)
        #expect(publisher.publish(made(snapshotB()), now: Times.at(120)) == .failed)
        #expect(publisher.pending == made(snapshotB()), "only the newest generation is pending")

        storage.base.setSaveFailure(nil)
        let saves = storage.saves
        #expect(publisher.retryPending(now: Times.at(130)) == .written)
        #expect(storage.saves == saves + 1, "one write, not the sign-out and then B")
        #expect(titles(in: file) == ["Task today"])
        #expect(publisher.publish(made(signedOut()), now: Times.at(140)) == .stale)
        #expect(publisher.publish(made(snapshotA()), now: Times.at(140)) == .stale)
        #expect(titles(in: file) == ["Task today"])
    }

    @Test("A file that cannot be read: a sign-out still clears it, a Today with titles waits")
    func unreadableFile() {
        let publisher = publisher()
        publisher.publish(made(snapshotA()), now: Times.now)
        storage.base.setLoadFailure(TestFailure.diskFull)
        #expect(publisher.publish(made(signedOut()), now: Times.at(60)) == .written)
        #expect(reloads.count == 2)
        #expect(publisher.publish(made(snapshotB()), now: Times.at(120)) == .failed, "cannot tell it is newer")
        storage.base.setLoadFailure(nil)
        #expect(file.read()?.status == .signedOut, "the sign-out went over the unreadable file")

        #expect(publisher.retryPending(now: Times.at(130)) == .written)
        #expect(titles(in: file) == ["Task today"])
    }

    @Test("Settling a pending write by finding it in place still reloads the complications")
    func foundInPlace() {
        let publisher = publisher()
        publisher.publish(made(snapshotA()), now: Times.now)
        storage.base.setSaveFailure(TestFailure.diskFull)
        publisher.publish(made(signedOut()), now: Times.at(60))
        storage.base.setSaveFailure(nil)
        // The file got the sign-out after all (a write reported as failed, another run).
        #expect(file.update(to: made(signedOut()), now: Times.at(60)) == .written)
        let reloaded = reloads.count
        #expect(publisher.retryPending(now: Times.at(70)) == .unchanged)
        #expect(publisher.pending == nil)
        #expect(reloads.count == reloaded + 1)
    }

    @Test("The App Group's folder is missing: the write waits until it is there, then is written")
    func missingFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "complication-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let available = Mutex(false)
        let folder = root.appendingPathComponent("OpenTodo/Extensions", isDirectory: true)
        let located = LocatedFileWatchBridgeStorage(named: "complication.json") {
            guard available.withLock({ $0 }) else { throw CocoaError(.fileNoSuchFile) }
            return folder
        }
        let publisher = publisher(on: located)
        #expect(publisher.publish(made(signedOut()), now: Times.at(60)) == .failed)
        #expect(publisher.publish(made(snapshotB()), now: Times.at(120)) == .failed)
        #expect(reloads.count == 0)

        available.withLock { $0 = true }
        #expect(!FileManager.default.fileExists(atPath: folder.path), "not there yet: the write creates it")
        #expect(publisher.retryPending(now: Times.at(130)) == .written)
        #expect(reloads.count == 1)
        let stored = WatchComplicationFile(
            storage: FileWatchBridgeStorage(fileURL: folder.appendingPathComponent("complication.json")))
        #expect(titles(in: stored) == ["Task today"])
    }

    @Test("The Watch's own change to a pending Today replaces it; the newest state is written")
    func sameSourceReplacesPending() {
        let now = Times.at(120)
        let store = WatchTodayStore.inMemory(snapshot: snapshotB(), calendar: Times.calendar, now: { now })
        func current() -> WatchComplicationSnapshot {
            WatchComplicationSnapshot(snapshot: store.snapshot, queue: store.queue, now: now, calendar: Times.calendar)
        }
        let publisher = publisher()
        #expect(publisher.publish(current(), now: now) == .written)
        storage.base.setSaveFailure(TestFailure.diskFull)
        #expect(store.complete(Tasks.today.id))
        #expect(publisher.publish(current(), now: now) == .failed)
        #expect(publisher.pending?.days.first?.openCount == 0)
        // Undone before the storage recovered: what the file holds is right again, and the
        // completion that could not be written is not written later.
        #expect(store.uncomplete(Tasks.today.id))
        storage.base.setSaveFailure(nil)
        #expect(publisher.publish(current(), now: now) == .unchanged)
        #expect(publisher.pending == nil)
        #expect(publisher.retryPending(now: now) == nil)
        #expect(titles(in: file) == ["Task today"])
    }
}
