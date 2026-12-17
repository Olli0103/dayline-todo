import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Finding A-1: dates that builds before #82 stored in the user's own calendar are
/// repaired once per account, through the outbox, where exactly one date fits.
@Suite("Dates stored in another calendar are repaired once per account", .timeLimit(.minutes(2)))
struct LiveStoredDateRepairTests {
    /// Today, 16 December 2026, as a device set to the Buddhist calendar stored it.
    private static let buddhist = CalendarDay(year: 2569, month: 12, day: 16)
    private static let meant = CalendarDay(year: 2026, month: 12, day: 16)
    /// A Persian date the Gregorian calendar does not have: 21 May 2026.
    private static let persian = "1405-02-31"
    private static let persianMeant = CalendarDay(year: 2026, month: 5, day: 21)
    /// Just after the harness clock's first edits, before the repair (the clock moves on).
    private static let later: Int64 = 1_773_223_201_000

    /// The account after a sync, with a task an old build stored with `due`.
    private func synced(_ kind: StoreKind, due: Due) async throws -> (Harness, TaskID) {
        let h = try await Harness(kind)
        let (id, _) = try await h.create("Renew passport", due: due)
        await h.repository.refresh()
        try #require(try await h.outbox().isEmpty, "the old build's edit was sent")
        return (h, id)
    }

    @Test("One run writes the one date that fits through the outbox", arguments: StoreKind.allCases)
    func repairsThroughOutbox(_ kind: StoreKind) async throws {
        let stored = Due(date: Self.buddhist, time: WallTime(hour: 9), timeZoneIdentifier: "Asia/Bangkok")
        let (h, id) = try await synced(kind, due: stored)

        let report = try #require(try await h.repository.repairStoredDatesOnce())
        #expect(report.repaired == [.init(taskID: id, field: "due", stored: "2569-12-16", written: Self.meant)])
        #expect(report.left.isEmpty)
        #expect(report.rederived.isEmpty)

        let task = try #require(try await h.task(id))
        #expect(task.due == Due(date: Self.meant, time: WallTime(hour: 9), timeZoneIdentifier: "Asia/Bangkok"))
        let outbox = try await h.outbox()
        #expect(outbox.map(\.field) == ["due"], "one edit of the due date: \(outbox.map(\.field))")
        #expect(outbox.allSatisfy { $0.entity == .task(id) && $0.status == .pending })
        let sent = try JSONDecoder().decode(Due.self, from: try #require(outbox.first).value)
        #expect(sent == task.due)
        #expect(try await h.repository.storedDateRepairReport() == report, "the run is on record")

        await h.repository.refresh()
        #expect(try await h.outbox().isEmpty, "the repair was sent")
    }

    @Test("A second run writes nothing, before and after the repair was sent", arguments: StoreKind.allCases)
    func secondRunWritesNothing(_ kind: StoreKind) async throws {
        let (h, id) = try await synced(kind, due: .allDay(Self.buddhist))
        let first = try #require(try await h.repository.repairStoredDatesOnce())
        let outbox = try await h.outbox()
        let task = try await h.task(id)

        #expect(try await h.repository.repairStoredDatesOnce() == nil)
        #expect(try await h.outbox() == outbox)
        #expect(try await h.task(id) == task)

        await h.repository.refresh()
        #expect(try await h.repository.repairStoredDatesOnce() == nil)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.repository.storedDateRepairReport() == first)
    }

    @Test("A date no known calendar explains is left as it is and recorded")
    func unexplainedDateIsLeft() async throws {
        let unexplained = CalendarDay(year: 3000, month: 1, day: 1)
        let (h, id) = try await synced(.sqlite, due: .allDay(unexplained))

        let report = try #require(try await h.repository.repairStoredDatesOnce())
        #expect(report.repaired.isEmpty)
        #expect(report.left == [.init(taskID: id, field: "due", stored: "3000-01-01", written: nil)])
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task(id)?.due == .allDay(unexplained))
    }

    @Test("The repair waits for the account's first sync")
    func waitsForFirstSync() async throws {
        let h = try await Harness()
        let (id, _) = try await h.create("Renew passport", due: .allDay(Self.buddhist))
        let run = Task { try await h.repository.repairStoredDatesOnce() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(try await h.repository.storedDateRepairReport() == nil, "nothing decided before a sync")

        await h.repository.refresh()
        let report = try #require(try await run.value)
        #expect(report.repaired.map(\.taskID) == [id])
    }

    @Test("A cancelled wait for the first sync writes nothing")
    func cancelledWait() async throws {
        let h = try await Harness()
        try await h.create("Renew passport", due: .allDay(Self.buddhist))
        let run = Task { try await h.repository.repairStoredDatesOnce() }
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(try await h.repository.storedDateRepairReport() == nil)
    }

    private static let errands = ProjectID("errands")

    /// An account with a task in Errands whose due date an old build stored as `stored`,
    /// a day the Gregorian calendar does not have: synced as written, and the row holding
    /// it, so the row can't be read.
    private func unreadable(_ stored: CalendarDay) async throws -> (Harness, TaskID) {
        let h = try await Harness(.sqlite, projects: [Project(id: Self.errands, name: "Errands")])
        let id = TaskID.generate()
        let task = TaskItem(id: id, title: "Renew passport", projectID: Self.errands, createdAt: h.clock.now)
        try await h.repository.perform(.create(id: .generate(), task: task))
        await h.repository.refresh()
        h.server.write(id, "due", .object(["date": .string(stored.description)]), ts: Self.later)
        await h.repository.refresh()
        try await h.store.write { tx in
            guard var task = try tx.task(id) else { return }
            task.due = .allDay(stored)
            try tx.upsertTask(task)
        }
        await #expect(throws: LocalStoreError.self) { try await h.store.task(id) }
        h.clock.advance(by: 60)
        let listed = await firstValue(from: h.repository.project(Self.errands))
        #expect(listed?.contains { $0.id == id } == false, "left out of the list")
        #expect(await firstValue(from: h.repository.openTaskCounts())?.projects[Self.errands] == 1, "but counted")
        return (h, id)
    }

    /// The project's list once it holds `id`, and its count.
    private func listedAndCounted(_ h: Harness, _ id: TaskID) async throws -> ([TaskItem], Int?) {
        let list = try #require(await firstValue(from: h.repository.project(Self.errands)) { $0.contains { $0.id == id } })
        return (list, await firstValue(from: h.repository.openTaskCounts())?.projects[Self.errands])
    }

    @Test("An unreadable row is derived anew and repaired; the project's list and count then agree")
    func unreadableRow() async throws {
        let (h, id) = try await unreadable(CalendarDay(year: 1405, month: 2, day: 31))

        let report = try #require(try await h.repository.repairStoredDatesOnce())
        #expect(report.rederived == [id])
        #expect(report.repaired == [.init(taskID: id, field: "due", stored: Self.persian, written: Self.persianMeant)])

        let (list, count) = try await listedAndCounted(h, id)
        #expect(list.map(\.id) == [id])
        #expect(list.first?.due == .allDay(Self.persianMeant))
        #expect(count == list.count)
        let outbox = try await h.outbox()
        #expect(outbox.map(\.field) == ["due"])
        #expect(try JSONDecoder().decode(Due.self, from: try #require(outbox.first).value) == .allDay(Self.persianMeant))
    }

    @Test("An unreadable row whose date nothing explains is listed without it and counted alike")
    func unreadableRowLeft() async throws {
        // 30 February 3000: no known calendar maps it near now.
        let (h, id) = try await unreadable(CalendarDay(year: 3000, month: 2, day: 30))

        let report = try #require(try await h.repository.repairStoredDatesOnce())
        #expect(report.rederived == [id])
        #expect(report.left == [.init(taskID: id, field: "due", stored: "3000-02-30", written: nil)])
        let (list, count) = try await listedAndCounted(h, id)
        #expect(list.map(\.id) == [id])
        #expect(list.first?.due == nil, "the value that is no day stays in the synced register only")
        #expect(count == list.count)
        #expect(try await h.outbox().isEmpty)
    }
}
