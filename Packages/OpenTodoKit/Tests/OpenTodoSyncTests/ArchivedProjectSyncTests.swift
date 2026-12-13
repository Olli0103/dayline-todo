import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Issue #418: a project's `archived` (a boolean of the project, upstream docs/sync.md
/// v1.15.0, "Schema (v1)") is read into the project's row.
@Suite("SyncEngine: archived projects")
struct ArchivedProjectSyncTests {
    @Test("A pulled archived op marks the project; unarchiving clears it")
    func materialized() async throws {
        let server = FakeSyncServer()
        server.write("project", "a", "name", .string("Website"), ts: 1)
        server.write("project", "a", "position", .number(1), ts: 1)
        server.write("project", "a", "archived", .bool(false), ts: 1)
        server.write("project", "b", "name", .string("Trip 2026"), ts: 2)
        server.write("project", "b", "position", .number(2), ts: 2)
        server.write("project", "b", "archived", .bool(true), ts: 3)
        // No `archived` op at all: not archived.
        server.write("project", "c", "name", .string("Garden"), ts: 4)
        server.write("project", "c", "position", .number(3), ts: 4)
        let device = Device("opentodo-apple:device-a")

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics.isEmpty)
        let projects = try await device.store.projectsSnapshot()
        #expect(projects.map(\.id) == ["a", "b", "c"], "An archived project is not deleted")
        #expect(projects.map(\.isArchived) == [false, true, false])

        // Restored on the web.
        server.write("project", "b", "archived", .bool(false), ts: 5)
        _ = await device.engine(server).sync()
        #expect(try await device.store.projectsSnapshot().map(\.isArchived) == [false, false, false])
    }
}
