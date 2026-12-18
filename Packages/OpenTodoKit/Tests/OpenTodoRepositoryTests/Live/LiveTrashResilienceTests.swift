import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// The Trash stays open through a damaged row and a failed read, as the store's observed
/// lists do (audit A-5): it leaves the damaged task out, keeps its last list while reading
/// fails and reads again.
@Suite("LiveRepository: Trash after a damaged row or a failed read")
struct LiveTrashResilienceTests {
    private let deletedAt = Fixtures.referenceDate.addingTimeInterval(-86_400)

    /// A repository on an SQLite store whose database the test can reach, with two tasks in
    /// the Trash.
    private func makeRepository() async throws -> (LiveRepository, DatabaseQueue, Harness) {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let deletedAt = deletedAt
        try await store.write { tx in
            for id in ["first", "bad"] {
                try tx.upsertTask(
                    TaskItem(id: TaskID(id), title: "Synthetic \(id)", deletedAt: deletedAt, createdAt: deletedAt))
            }
        }
        let h = try await Harness()
        let repository = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
        return (repository, queue, h)
    }

    /// Deletes a new task through the repository: a local change, which the Trash reads
    /// again after.
    private func deleteNewTask(_ id: TaskID, in repository: LiveRepository, h: Harness) async throws {
        let task = TaskItem(id: id, title: "Synthetic \(id.rawValue)", createdAt: h.clock.now)
        _ = try await repository.perform(.create(id: .generate(), task: task))
        _ = try await repository.perform(.delete(id: .generate(), task: task))
    }

    @Test("A task whose stored values can't be read is left out of the Trash, which goes on")
    func damagedRow() async throws {
        let (repository, queue, h) = try await makeRepository()
        let trash = repository.trash()
        #expect(await firstValue(from: trash)?.map(\.id) == [.task("bad"), .task("first")])

        // JSON, as the column's trigger needs, but no list of label IDs.
        try await queue.write { db in
            try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]' WHERE id = 'bad'")
        }
        try await deleteNewTask("later", in: repository, h: h)
        let shown = await firstValue(from: trash) { $0.contains { $0.id == .task("later") } }
        #expect(shown?.map(\.id) == [.task("later"), .task("first")])

        // The stream goes on, and the row is still stored.
        try await deleteNewTask("latest", in: repository, h: h)
        #expect(await firstValue(from: trash) { $0.contains { $0.id == .task("latest") } } != nil)
        #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM tasks WHERE id = 'bad'") } == 1)
    }

    @Test("While the Trash can't be read it keeps its list, and it reads again without a new change")
    func failedRead() async throws {
        let (repository, queue, h) = try await makeRepository()
        let trash = repository.trash()
        #expect(await firstValue(from: trash)?.count == 2)

        // Every read of the Trash fails while the projects are away.
        try await queue.write { db in try db.execute(sql: "ALTER TABLE projects RENAME TO projects_away") }
        try await deleteNewTask("while-failing", in: repository, h: h)
        try await Task.sleep(for: .milliseconds(200))
        try await queue.write { db in try db.execute(sql: "ALTER TABLE projects_away RENAME TO projects") }

        // No new change: the retry reads it.
        let shown = await firstValue(from: trash) { $0.contains { $0.id == .task("while-failing") } }
        #expect(shown?.count == 3)
        try await deleteNewTask("after", in: repository, h: h)
        #expect(await firstValue(from: trash) { $0.contains { $0.id == .task("after") } }?.count == 4)
    }
}
