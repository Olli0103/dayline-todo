import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing
@testable import OpenTodoRepository

@Suite("LiveRepository: refresh")
struct LiveRefreshTests {
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    @Test("Refresh brings the server's tasks, tombstones and projects", arguments: StoreKind.allCases)
    func refresh(kind: StoreKind) async throws {
        let gone = TaskItem(id: "gone", title: "Deleted elsewhere", createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [gone], projects: [Project(id: "old-project", name: "Old")])
        h.server.seed(
            TaskItem(id: "new", title: "From the web app", projectID: "home", createdAt: Fixtures.referenceDate))
        var deleted = gone
        deleted.deletedAt = Fixtures.referenceDate
        h.server.seed(deleted)
        h.server.write("project", "home", "name", .string("Home"), ts: 1)
        h.server.write("project", "home", "position", .number(1), ts: 1)
        // Another device deleted the old project (a tombstone op, as the protocol does it).
        h.server.write("project", "old-project", "deleted_at", .number(1_773_223_200_000), ts: 2)

        await h.repository.refresh()

        // One protocol exchange from cursor 0 replaces the REST list reads (WP-30), after the
        // server's version was read (issue #31).
        #expect(h.server.requests == ["GET /api/v1/health", "POST /api/v1/sync"])
        #expect(try await h.task("new")?.title == "From the web app")
        #expect(try await h.task("gone")?.isDeleted == true)
        #expect(try await h.store.projectsSnapshot().map(\.id) == ["home"])
        #expect(try await h.store.projectSnapshot("home").map(\.id) == ["new"])
        let status = try await h.repository.statusSnapshot()
        #expect(status.lastSyncedAt == Fixtures.referenceDate)
        #expect(status.lastError == nil)
    }

    @Test("A pull never overwrites fields with unconfirmed, newer local edits", arguments: StoreKind.allCases)
    func pullKeepsPendingEdits(kind: StoreKind) async throws {
        let original = TaskItem(id: "task-1", title: "Original", createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)
        var local = original
        local.title = "Edited offline"
        try await h.repository.perform(try #require(Command.update(original, to: local)))
        // Meanwhile another device changed the title and the due date (with older clocks).
        h.server.write("task-1", "title", .string("Edited on the web"), ts: 5)
        h.server.write("task-1", "due", .object(["date": .string("2026-03-11")]), ts: 5)
        // The server takes the pull but not yet the edit, so it stays unconfirmed.
        h.server.update { state in state.refuse = { $0.field == "title" ? "rate_limited" : nil } }

        await h.repository.refresh()

        #expect(await h.repository.diagnostics().isEmpty)
        h.server.update { state in state.refuse = { _ in nil } }
        let stored = try #require(try await h.task("task-1"))
        #expect(stored.title == "Edited offline")
        #expect(stored.due == .allDay(Self.day))
        #expect(stored.syncState == .notSynced)

        // Once the edit is confirmed, the next pull takes whatever the server holds.
        await h.repository.refresh()
        #expect(try await h.task("task-1")?.title == "Edited offline")
        #expect(try await h.task("task-1")?.syncState == .synced)
    }

    @Test("SQLite search follows pulled text edits and is stable when older ops replay")
    func searchAfterReplay() async throws {
        let h = try await Harness(.sqlite)
        h.server.seed(TaskItem(id: "synthetic", title: "Synthetic orchid", notes: "Synthetic cactus", createdAt: h.clock.now))
        await h.repository.refresh()
        #expect(try await h.store.searchSnapshot("cactus").map(\.id) == ["synthetic"])

        h.server.write("synthetic", "priority", .number(2), ts: 2)
        h.server.write("synthetic", "title", .string("Synthetic dahlia"), ts: 3)
        h.server.write("synthetic", "description", .string("Synthetic rose"), ts: 3)
        await h.repository.refresh()
        #expect(try await h.store.searchSnapshot("rose").map(\.id) == ["synthetic"])
        h.server.write("synthetic", "description", .null, ts: 4)
        await h.repository.refresh()

        // Deliver the older operations again at later positions in the pull.
        h.server.update { state in
            for var op in Array(state.log.dropLast()) {
                op.seq = Int64(state.log.count + 1)
                state.log.append(op)
            }
        }
        await h.repository.refresh()
        #expect(try await h.task("synthetic")?.priority == 2)
        #expect(try await h.store.searchSnapshot("dahlia").map(\.id) == ["synthetic"])
        for stale in ["orchid", "cactus", "rose"] {
            #expect(try await h.store.searchSnapshot(stale).isEmpty)
        }
        #expect(try await h.store.syncCheckpoint().cursor == h.server.state.withLock { Int64($0.log.count) })
    }

    @Test("Refresh sends pending changes first and skips the pull when offline")
    func refreshOffline() async throws {
        let h = try await Harness()
        h.server.update { $0.network = .offline }
        let (id, _) = try await h.create("Offline")
        await h.repository.refresh()
        // Nothing reached the server.
        #expect(h.server.syncCalls.isEmpty)
        #expect(try await h.task(id)?.title == "Offline")
        #expect(try await h.repository.statusSnapshot().isOffline)

        h.server.update { $0.network = .up }
        await h.repository.refresh()
        // One exchange sends the pending change and pulls (WP-30: no separate REST pull).
        #expect(h.server.syncCalls.count == 1)
        #expect(h.server.syncCalls.first?.ops.isEmpty == false)
        #expect(h.server.requests.allSatisfy { $0 == "POST /api/v1/sync" || $0 == "GET /api/v1/health" })
        #expect(try await h.task(id)?.syncState == .synced)
    }

    @Test("A pulled value that does not decode is skipped and reported; the rest is used")
    func malformedItem() async throws {
        let h = try await Harness()
        h.server.seed(TaskItem(id: "good", title: "Fine", createdAt: Fixtures.referenceDate))
        h.server.write("broken", "title", .string("Bad date"), ts: 1)
        h.server.write("broken", "due", .object(["date": .string("2026-02-30")]), ts: 1)

        await h.repository.refresh()

        #expect(try await h.task("good")?.title == "Fine")
        // Field-level sync: the task is kept with its good fields, only the bad one skipped.
        #expect(try await h.task("broken")?.title == "Bad date")
        #expect(try await h.task("broken")?.due == nil)
        let diagnostics = await h.repository.diagnostics()
        #expect(diagnostics == [.sync(.skippedValue(entity: .task("broken"), field: "due"))])
        #expect(try await h.repository.statusSnapshot().lastError == nil)
    }
}
