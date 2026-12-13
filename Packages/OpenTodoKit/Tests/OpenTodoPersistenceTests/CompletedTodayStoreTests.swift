import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// The "completed today" query (issue #75): every store returns what the model rule
/// (``CompletedToday``) returns, minus tasks of a deleted project.
@Suite("LocalStore: completed today")
struct CompletedTodayStoreTests {
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    let now = Fixtures.referenceDate
    let berlin = Self.calendar("Europe/Berlin")

    func task(
        _ id: TaskID, completedAt: Date?, deletedAt: Date? = nil, projectID: ProjectID? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Task \(id)", completedAt: completedAt, deletedAt: deletedAt, projectID: projectID,
            createdAt: Date(timeIntervalSince1970: 0))
    }

    /// Completions around the edges of 11 March 2026 in Berlin, plus a task of a deleted
    /// project and one of a live project.
    var tasks: [TaskItem] {
        let day = CompletedToday.interval(now: now, calendar: berlin)
        return [
            task("start", completedAt: day.lowerBound),
            task("last-ms", completedAt: day.upperBound.addingTimeInterval(-0.001)),
            task("yesterday", completedAt: day.lowerBound.addingTimeInterval(-0.001)),
            task("tomorrow", completedAt: day.upperBound),
            task("open", completedAt: nil),
            task("deleted", completedAt: now, deletedAt: now),
            task("same-time-b", completedAt: now.addingTimeInterval(-60)),
            task("same-time-a", completedAt: now.addingTimeInterval(-60)),
            task("in-deleted-project", completedAt: now, projectID: "gone"),
            task("in-project", completedAt: now.addingTimeInterval(-30), projectID: "kept"),
        ]
    }

    func seeded(_ kind: StoreKind) async throws -> any LocalStore {
        let store = try kind.make()
        let tasks = tasks
        let now = now
        try await store.write { tx in
            try tx.upsertProject(Project(id: "gone", name: "Gone", position: 0))
            try tx.upsertProject(Project(id: "kept", name: "Kept", position: 1))
            try tx.setProjectDeletedAt("gone", now)
            for task in tasks { try tx.upsertTask(task) }
        }
        return store
    }

    @Test("Completed within the local day, most recent first; never deleted or in a deleted project",
          arguments: StoreKind.allCases)
    func snapshot(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let ids = try await store.completedTodaySnapshot(now: now, calendar: berlin).map(\.id)
        #expect(ids == ["last-ms", "in-project", "same-time-a", "same-time-b", "start"])
    }

    @Test("Every store agrees with the model rule, in every time zone and at every hour", arguments: StoreKind.allCases)
    func parity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let visible = tasks.filter { $0.projectID != "gone" }
        let zones = ["Europe/Berlin", "America/New_York", "Pacific/Honolulu", "Pacific/Kiritimati", "Asia/Kolkata"]
        for zone in zones {
            let calendar = Self.calendar(zone)
            for hour in stride(from: -36, through: 36, by: 5) {
                let at = now.addingTimeInterval(TimeInterval(hour) * 3_600)
                let expected = CompletedToday.tasks(visible, now: at, calendar: calendar).map(\.id)
                let actual = try await store.completedTodaySnapshot(now: at, calendar: calendar).map(\.id)
                #expect(actual == expected, "\(zone) at \(hour) h")
            }
        }
    }

    @Test("With a 04:30 day start every store agrees with the model rule (issue #139)", arguments: StoreKind.allCases)
    func dayStartParity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let visible = tasks.filter { $0.projectID != "gone" }
        for zone in ["Europe/Berlin", "America/New_York", "Pacific/Kiritimati"] {
            let calendar = Self.calendar(zone)
            for halfHour in stride(from: -72, through: 72, by: 5) {
                let at = now.addingTimeInterval(TimeInterval(halfHour) * 1_800)
                let expected = CompletedToday.tasks(visible, now: at, calendar: calendar, dayStartMinutes: 270)
                    .map(\.id)
                let actual = try await store.completedTodaySnapshot(now: at, calendar: calendar, dayStartMinutes: 270)
                    .map(\.id)
                #expect(actual == expected, "\(zone) at \(halfHour) half hours")
            }
        }
    }

    @Test("Before a 04:30 day start the previous evening's completions are listed", arguments: StoreKind.allCases)
    func dayStartBeforeMorning(kind: StoreKind) async throws {
        let store = try kind.make()
        let evening = try #require(berlin.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 22)))
        let twoAM = try #require(berlin.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 2)))
        let fiveAM = twoAM.addingTimeInterval(3 * 3_600)
        let done = task("evening", completedAt: evening)
        try await store.write { tx in try tx.upsertTask(done) }
        let atTwo = try await store.completedTodaySnapshot(now: twoAM, calendar: berlin, dayStartMinutes: 270)
        #expect(atTwo.map(\.id) == ["evening"])
        #expect(try await store.completedTodaySnapshot(now: twoAM, calendar: berlin).isEmpty, "Midnight: gone")
        let atFive = try await store.completedTodaySnapshot(now: fiveAM, calendar: berlin, dayStartMinutes: 270)
        #expect(atFive.isEmpty)
        let stream = store.observeCompletedToday(calendar: berlin, dayStartMinutes: 270, now: { twoAM })
        #expect(await value(from: stream) { !$0.isEmpty }?.map(\.id) == ["evening"])
    }

    @Test("The in-memory and the SQLite store return the same rows, sync state included")
    func storesAgree() async throws {
        var results: [[TaskItem]] = []
        for kind in StoreKind.allCases {
            let store = try await seeded(kind)
            try await store.applyLocalChange(
                LocalChange(
                    commandID: "c1", ops: [LocalOp(entity: .task("start"), field: "title", value: json("\"S\""))],
                    now: now))
            let completed = try await store.completedTodaySnapshot(now: now, calendar: berlin)
            #expect(completed.first { $0.id == "start" }?.syncState == .notSynced)
            results.append(completed)
        }
        #expect(results.count == StoreKind.allCases.count)
        #expect(results.allSatisfy { $0 == results[0] })
    }

    @Test("The query is observable: a completion shows up, a reopening drops out", arguments: StoreKind.allCases)
    func observable(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let now = now
        let stream = store.observeCompletedToday(calendar: berlin, now: { now })
        var open = try #require(try await store.task("open"))
        open.completedAt = now
        let completed = open
        try await store.write { tx in try tx.upsertTask(completed) }
        #expect(await value(from: stream) { $0.contains { $0.id == "open" } } != nil)

        let reopened = task("open", completedAt: nil)
        try await store.write { tx in try tx.upsertTask(reopened) }
        #expect(await value(from: stream) { !$0.contains { $0.id == "open" } } != nil)
    }
}
