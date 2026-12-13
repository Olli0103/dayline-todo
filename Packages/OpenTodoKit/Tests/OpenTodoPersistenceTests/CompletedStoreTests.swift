import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// The Completed list query (issues #89, #168): every store returns what the model rule
/// (``CompletedList``) returns, minus tasks of a deleted project, one page at a time.
@Suite("LocalStore: completed")
struct CompletedStoreTests {
    let now = Fixtures.referenceDate

    func task(
        _ id: TaskID, completedAt: Date?, deletedAt: Date? = nil, projectID: ProjectID? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Task \(id)", completedAt: completedAt, deletedAt: deletedAt, projectID: projectID,
            createdAt: Date(timeIntervalSince1970: 0))
    }

    var tasks: [TaskItem] {
        [
            task("open", completedAt: nil),
            task("old", completedAt: now.addingTimeInterval(-90 * 86_400)),
            task("deleted", completedAt: now, deletedAt: now),
            task("same-time-b", completedAt: now.addingTimeInterval(-86_400), projectID: "kept"),
            task("same-time-a", completedAt: now.addingTimeInterval(-86_400), projectID: "kept"),
            task("in-deleted-project", completedAt: now, projectID: "gone"),
            task("in-project", completedAt: now.addingTimeInterval(-30), projectID: "kept"),
            task("open-in-project", completedAt: nil, projectID: "kept"),
            task("future", completedAt: now.addingTimeInterval(86_400)),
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

    @Test("Every completed task, most recent first; never open, deleted or in a deleted project",
          arguments: StoreKind.allCases)
    func snapshot(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let all = try await store.completedSnapshot(.all, limit: .max)
        #expect(all.tasks.map(\.id) == ["future", "in-project", "same-time-a", "same-time-b", "old"])
        #expect(all.totalCount == 5 && !all.hasMore)
        #expect(
            try await store.completedSnapshot(.project("kept"), limit: .max).tasks.map(\.id)
                == ["in-project", "same-time-a", "same-time-b"])
        #expect(
            try await store.completedSnapshot(.project("gone"), limit: .max) == CompletedPage(),
            "A deleted project hides its tasks")
        #expect(try await store.completedSnapshot(.project("unknown"), limit: .max) == CompletedPage())
    }

    @Test("A page is the newest tasks of the list and says how many there are", arguments: StoreKind.allCases)
    func paging(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        // The cut falls between two tasks completed at the same time: the ID decides.
        let first = try await store.completedSnapshot(.all, limit: 3)
        #expect(first.tasks.map(\.id) == ["future", "in-project", "same-time-a"])
        #expect(first.totalCount == 5 && first.hasMore)
        let second = try await store.completedSnapshot(.all, limit: 4)
        #expect(second.tasks.map(\.id) == ["future", "in-project", "same-time-a", "same-time-b"])
        #expect(second.hasMore)
        let project = try await store.completedSnapshot(.project("kept"), limit: 1)
        #expect(project.tasks.map(\.id) == ["in-project"] && project.totalCount == 3)
        #expect(try await store.completedSnapshot(.all, limit: 5).hasMore == false)
        let none = try await store.completedSnapshot(.all, limit: 0)
        #expect(none.tasks.isEmpty && none.totalCount == 5)
    }

    @Test("Every store agrees with the model rule, whole and paged", arguments: StoreKind.allCases)
    func parity(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let visible = tasks.filter { $0.projectID != "gone" }
        for scope in [CompletedScope.all, .project("kept"), .project("gone"), .project("unknown")] {
            for limit in [0, 1, 2, 3, 4, 5, 6, Int.max] {
                let expected = CompletedList.page(visible, in: scope, limit: limit)
                let page = try await store.completedSnapshot(scope, limit: limit)
                #expect(page.tasks.map(\.id) == expected.tasks.map(\.id), "\(scope) \(limit)")
                #expect(page.totalCount == expected.totalCount, "\(scope) \(limit)")
            }
        }
    }

    @Test("The in-memory and the SQLite store return the same rows, sync state and server facts included")
    func storesAgree() async throws {
        var results: [CompletedPage] = []
        for kind in StoreKind.allCases {
            let store = try await seeded(kind)
            try await store.applyLocalChange(
                LocalChange(
                    commandID: "c1", ops: [LocalOp(entity: .task("old"), field: "title", value: json("\"O\""))],
                    now: now))
            var skipped = task("skipped", completedAt: now.addingTimeInterval(-7_200), projectID: "kept")
            skipped.serverFacts = TaskServerFacts(
                seriesID: "series", occurrenceDate: CalendarDay(year: 2026, month: 3, day: 11), isSkipped: true)
            let occurrence = skipped
            try await store.write { tx in try tx.upsertTask(occurrence) }
            let completed = try await store.completedSnapshot(.all, limit: .max)
            #expect(completed.tasks.first { $0.id == "old" }?.syncState == .notSynced)
            // Issue #83: a skipped record is not a completion, in either store.
            #expect(!completed.tasks.contains { $0.id == "skipped" })
            #expect(try await store.task("skipped")?.serverFacts.isSkipped == true, "Stored, only not listed")
            results.append(completed)
        }
        #expect(results.count == StoreKind.allCases.count)
        #expect(results.allSatisfy { $0 == results[0] })
    }

    @Test(
        "A skipped occurrence record is not listed or counted, today included; reopened it is an open task",
        arguments: StoreKind.allCases)
    func skippedRecords(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let facts = { (skipped: Bool) in
            TaskServerFacts(
                seriesID: "series", occurrenceDate: CalendarDay(year: 2026, month: 3, day: 11), isSkipped: skipped)
        }
        var done = task("done-record", completedAt: now.addingTimeInterval(-10), projectID: "kept")
        done.serverFacts = facts(false)
        var skipped = task("skipped-record", completedAt: now.addingTimeInterval(-120), projectID: "kept")
        skipped.serverFacts = facts(true)
        let records = [done, skipped]
        try await store.write { tx in for record in records { try tx.upsertTask(record) } }

        let all = try await store.completedSnapshot(.all, limit: .max)
        #expect(all.tasks.contains { $0.id == "done-record" })
        #expect(!all.tasks.contains { $0.id == "skipped-record" })
        #expect(all.totalCount == 6, "The five completed tasks and the done record; the skipped one is not counted")
        let kept = try await store.completedSnapshot(.project("kept"), limit: 1)
        #expect(kept.totalCount == 4 && kept.tasks.map(\.id) == ["done-record"])
        let today = try await store.completedTodaySnapshot(
            now: now, calendar: Fixtures.referenceCalendar, dayStartMinutes: 0)
        #expect(today.contains { $0.id == "done-record" })
        #expect(!today.contains { $0.id == "skipped-record" })

        // Reopened on another device (`completed_at: null`, `skipped` left as it is):
        // an open occurrence, in its project's open list (docs/server-contract.md).
        var reopened = skipped
        reopened.completedAt = nil
        let open = reopened
        try await store.write { tx in try tx.upsertTask(open) }
        #expect(try await store.projectSnapshot("kept").contains { $0.id == "skipped-record" })
        #expect(try await !store.completedSnapshot(.all, limit: .max).tasks.contains { $0.id == "skipped-record" })
    }

    @Test("The query is observable: a completion shows up, a reopening drops out", arguments: StoreKind.allCases)
    func observable(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let all = store.observeCompleted(.all, limit: .max)
        let project = store.observeCompleted(.project("kept"), limit: .max)
        var open = try #require(try await store.task("open-in-project"))
        open.completedAt = now
        let completed = open
        try await store.write { tx in try tx.upsertTask(completed) }
        let expectedOrder: [TaskID] = ["future", "open-in-project"]
        #expect(await value(from: all) { Array($0.tasks.prefix(2).map(\.id)) == expectedOrder } != nil)
        #expect(await value(from: project) { $0.tasks.first?.id == "open-in-project" } != nil)

        let reopened = task("open-in-project", completedAt: nil, projectID: "kept")
        try await store.write { tx in try tx.upsertTask(reopened) }
        #expect(await value(from: all) { !$0.tasks.contains { $0.id == "open-in-project" } } != nil)
        #expect(await value(from: project) { !$0.tasks.contains { $0.id == "open-in-project" } } != nil)
    }

    @Test("An observed page stays its size: a new completion pushes the oldest row out", arguments: StoreKind.allCases)
    func observedPage(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let page = store.observeCompleted(.all, limit: 2)
        #expect(await value(from: page) { $0.tasks.map(\.id) == ["future", "in-project"] } != nil)

        var open = try #require(try await store.task("open"))
        open.completedAt = now.addingTimeInterval(2 * 86_400)
        let completed = open
        try await store.write { tx in try tx.upsertTask(completed) }
        let next = await value(from: page) { $0.totalCount == 6 }
        #expect(next?.tasks.map(\.id) == ["open", "future"])
        #expect(next?.hasMore == true)
    }
}
