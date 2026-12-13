import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// One documented protocol rule per test (upstream docs/sync.md v1.15.0).
@Suite("SyncEngine: protocol rules")
struct SyncEngineProtocolTests {
    @Test("A run pushes the outbox, pulls other devices' ops and stores the cursor in one exchange")
    func exchange() async throws {
        let server = FakeSyncServer()
        server.write("task", "remote-1", "title", .string("From the web"), ts: 10)
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("local-1", title: "Typed here")
        let queued = try await device.store.pendingOps(.all, limit: nil)

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.exchanges == 1)
        #expect(report.opsAcknowledged == queued.count)
        #expect(report.opsPulled == 1)
        let request = try #require(server.requests.first)
        #expect(request.ops.map(\.id) == queued.map(\.id.rawValue))
        #expect(request.cursor == 0)
        #expect(request.device == "opentodo-apple:device-a")
        #expect(Set(request.features ?? []) == ["clock_skew", "invalid_ops", "backfill_ack", "latest_docs"])
        #expect(request.tzOffset == 60)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await device.store.task("remote-1")?.title == "From the web")
        #expect(try await device.store.task("local-1")?.syncState == .synced)
        let checkpoint = try await device.store.syncCheckpoint()
        #expect(checkpoint.cursor == server.latestSeq)
        #expect(checkpoint.generation == "generation-1")
        #expect(checkpoint.lastSyncedAt == Fixtures.referenceDate)
        #expect(try await device.registerValues() == serverRegisterValues(server))
    }

    @Test("Pages are pulled until hasMore is false; latest_docs is sent until the first copy is complete")
    func paging() async throws {
        let server = FakeSyncServer()
        server.update { $0.pageSize = 3 }
        for index in 0..<10 {
            server.write("task", "remote-\(index)", "title", .string("Item \(index)"), ts: Int64(10 + index))
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(server.requests.count == 4)
        #expect(server.requests.map(\.cursor) == [0, 3, 6, 9])
        #expect(server.requests.allSatisfy { $0.features?.contains("latest_docs") == true })
        #expect(try await device.store.syncCheckpoint().cursor == 10)
        #expect(try await device.taskValues().count == 10)

        await engine.sync()
        #expect(server.requests.last?.features?.contains("latest_docs") == false)
        #expect(server.requests.last?.cursor == 10)
    }

    @Test("The winner rule: a newer pulled op beats an older local one, ties go to the greater device")
    func winnerRule() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Local")
        await device.engine(server).sync()
        let localTS = try #require(server.registers.first { $0.0.field == "title" }?.1.ts)

        // Same ts, greater device: wins. Smaller device at the same ts: loses.
        server.write("task", "t", "title", .string("Tie, greater device"), ts: localTS, device: "zz-device")
        server.write("task", "t", "title", .string("Tie, smaller device"), ts: localTS, device: "aa-device")
        await device.engine(server).sync()
        #expect(try await device.store.task("t")?.title == "Tie, greater device")

        // An older op never overwrites.
        server.write("task", "t", "priority", .number(4), ts: localTS + 100)
        server.write("task", "t", "priority", .number(2), ts: localTS + 50, device: "zz-later")
        await device.engine(server).sync()
        #expect(try await device.store.task("t")?.priority == 4)
    }

    @Test("A newer remote value beats a local edit that is still in the outbox, and the edit is still sent")
    func pendingEditAgainstNewerRemote() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Original")
        await device.engine(server).sync()
        try await device.edit("t", .title, JSONCoding.encode("Mine (older)"))
        let mine = try #require(try await device.store.pendingOps(.all, limit: nil).first)
        server.write("task", "t", "title", .string("Theirs (newer)"), ts: mine.ts + 1_000)

        await device.engine(server).sync()

        #expect(server.requests.last?.ops.map(\.id) == [mine.id.rawValue])
        #expect(server.values("task", "t")["title"] == .string("Theirs (newer)"))
        #expect(try await device.store.task("t")?.title == "Theirs (newer)")
    }

    @Test("A refused op is kept as rejected and the row shows the server's value from the same answer")
    func refusal() async throws {
        let server = FakeSyncServer()
        server.write("task", "shared", "title", .string("Server title"), ts: 5)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        server.update { state in state.refuse = { $0.field == "title" ? "forbidden" : nil } }
        try await device.edit("shared", .title, JSONCoding.encode("My title"))
        try await device.edit("shared", .priority, JSONCoding.encode(1))

        let report = await device.engine(server).sync()

        #expect(report.refused.map(\.reason) == ["forbidden"])
        let task = try #require(try await device.store.task("shared"))
        #expect(task.title == "Server title")
        #expect(task.priority == 1)
        #expect(task.syncState == .rejected(reason: "forbidden"))
        // Refused ops are never offered again.
        let requests = server.requests.count
        await device.engine(server).sync()
        #expect(server.requests.count == requests + 1)
        #expect(server.requests.last?.ops.isEmpty == true)
    }

    @Test("unknown_field is kept as failed; rate_limited stays pending and stops the run")
    func temporaryRefusals() async throws {
        let server = FakeSyncServer()
        server.update { state in state.refuse = { $0.field == "labels" ? "unknown_field" : nil } }
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Labels")
        await device.engine(server).sync()
        let left = try await device.store.pendingOps(.all, limit: nil)
        #expect(left.map(\.field) == ["labels"])
        #expect(left.first?.status.isFailed == true)

        server.update { state in state.refuse = { _ in "rate_limited" } }
        try await device.edit("t", .priority, JSONCoding.encode(2))
        let report = await device.engine(server).sync()
        #expect(report.outcome == .stopped(.rateLimited(retryAfter: nil)))
        let priority = try await device.store.pendingOps(.all, limit: nil).filter { $0.field == "priority" }
        #expect(priority.count == 1)
        #expect(priority.first?.status == .pending)
    }

    @Test("clock_skew: the clock is corrected and the refused ops are restamped and resent with the same IDs")
    func clockSkew() async throws {
        let server = FakeSyncServer()
        server.update { $0.maximumAhead = 60_000 }
        // The device clock runs ten minutes ahead of the server.
        let device = Device("opentodo-apple:device-a", clock: TestClock(Fixtures.referenceDate.addingTimeInterval(600)))
        try await device.createTask("t", title: "Skewed")
        let queued = try await device.store.pendingOps(.all, limit: nil)
        #expect(Set(queued.map(\.ts)).count == 1)

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(server.requests.count == 2)
        #expect(server.requests[1].ops.map(\.id) == queued.map(\.id.rawValue))
        let restamped = server.requests[1].ops.map(\.ts)
        #expect(Set(restamped).count == 1, "ops that shared a timestamp share the new one")
        let serverTime = server.backup().serverTime
        #expect(restamped[0] > serverTime && restamped[0] <= serverTime + 60_000)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.values("task", "t")["title"] == .string("Skewed"))
    }

    @Test("The device clock adopts serverTime − now as offset when it is more than 2 s off")
    func clockOffset() async throws {
        let server = FakeSyncServer()
        server.update { $0.serverTime = 1_773_223_200_000 + 60_000 }
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        #expect(try await device.store.syncCheckpoint().clock.offset == 60_000)

        server.update { $0.serverTime = 1_773_223_200_000 + 1_000 }
        await device.engine(server).sync()
        #expect(try await device.store.syncCheckpoint().clock.offset == 0)
    }

    @Test("A changed generation re-emits every register, keeps the outbox and pulls from cursor 0")
    func generationChange() async throws {
        let server = FakeSyncServer()
        let empty = server.backup()
        server.write("task", "remote", "title", .string("Remote"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Before restore")
        await device.engine(server).sync()
        #expect(!(try await device.registerValues()).isEmpty)

        // Restored from a backup that has nothing; the device has an unsent edit.
        server.restore(empty, generation: "generation-2")
        try await device.edit("t", .priority, JSONCoding.encode(3))

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.values("task", "t")["title"] == .string("Before restore"))
        #expect(server.values("task", "t")["priority"] == .number(3))
        #expect(server.values("task", "remote")["title"] == .string("Remote"))
        #expect(try await device.registerValues() == serverRegisterValues(server))
        // The request after the restore started again from cursor 0.
        #expect(server.requests.contains { $0.cursor == 0 && !$0.ops.isEmpty && $0 != server.requests[0] })
    }

    @Test("Purge markers remove the row, its registers and its outbox ops")
    func purgeMarker() async throws {
        let server = FakeSyncServer()
        server.write("task", "old", "title", .string("Old"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        #expect(try await device.store.task("old") != nil)
        try await device.edit("old", .priority, JSONCoding.encode(2))
        server.purge("task", "old")
        // The offline edit arrives after the purge: the server drops it as a duplicate.

        await device.engine(server).sync()

        #expect(try await device.store.task("old") == nil)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await device.registerValues().keys.contains { $0.hasPrefix("task/old/") } == false)
    }

    @Test(
        "Pinned: a purged project also purges the tasks whose project_id is that project, with or without their markers",
        arguments: [false, true])
    func projectPurgeCascade(withTaskMarkers: Bool) async throws {
        let server = FakeSyncServer()
        server.write("project", "home", "name", .string("Home"), ts: 2)
        server.write("task", "in-home", "title", .string("In home"), ts: 3)
        server.write("task", "in-home", "project_id", .string("home"), ts: 3)
        server.write("task", "elsewhere", "title", .string("Elsewhere"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        #expect(try await device.project("home") != nil)

        server.purge("project", "home", withTaskMarkers: withTaskMarkers)
        await device.engine(server).sync()

        #expect(try await device.project("home") == nil)
        #expect(try await device.store.task("in-home") == nil)
        #expect(try await device.store.task("elsewhere") != nil)
    }

    @Test("A shared project that leaves memberships is purged with its tasks")
    func membershipRemoved() async throws {
        let server = FakeSyncServer()
        server.update { $0.memberships = ["shared"] }
        server.write("project", "shared", "name", .string("Shared"), ts: 2)
        server.write("task", "shared-task", "title", .string("Shared task"), ts: 3)
        server.write("task", "shared-task", "project_id", .string("shared"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        #expect(try await device.store.task("shared-task") != nil)

        server.update { $0.memberships = [] }
        await device.engine(server).sync()

        #expect(try await device.project("shared") == nil)
        #expect(try await device.store.task("shared-task") == nil)
    }

    @Test("Pinned: an answer without the memberships key purges nothing")
    func membershipsAbsent() async throws {
        let server = FakeSyncServer()
        server.update { $0.memberships = ["shared"] }
        server.write("project", "shared", "name", .string("Shared"), ts: 2)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()

        server.update { $0.memberships = nil }
        await device.engine(server).sync()

        #expect(try await device.project("shared") != nil)
    }

    @Test("backfillSeq is acknowledged in the next request")
    func backfill() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        #expect(server.requests.last?.backfillAck == 0)
        server.update { $0.backfillSeq = 42 }
        await engine.sync()
        await engine.sync()
        #expect(server.requests.last?.backfillAck == 42)
    }

    @Test("Fields this client does not model are kept as registers and re-sent after a restore")
    func unmodelledFields() async throws {
        let server = FakeSyncServer()
        let empty = server.backup()
        server.write("task", "t", "title", .string("Recurring"), ts: 3)
        server.write("task", "t", "rrule", .string("FREQ=WEEKLY"), ts: 3)
        server.write("comment", "c1", "body", .string("A comment"), ts: 4)
        server.write("user_prefs", "me", "day_start", .string("04:30"), ts: 5)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()

        #expect(try await device.registerValues()["task/t/rrule"] == JSONCoding.encode("FREQ=WEEKLY"))
        #expect(try await device.registerValues()["comment/c1/body"] != nil)
        #expect(try await UserPreferences.dayStartMinutes(in: device.store) == 270)

        server.restore(empty, generation: "generation-2")
        await device.engine(server).sync()
        #expect(server.values("task", "t")["rrule"] == .string("FREQ=WEEKLY"))
        #expect(server.values("comment", "c1")["body"] == .string("A comment"))
        // Another device's ops are re-sent under this device's ID only when the stored
        // device is reserved; ordinary device IDs are kept.
        #expect(server.requests.last(where: { !$0.ops.isEmpty })?.ops.allSatisfy { $0.device == "web-device" } == true)
    }

    @Test("A pulled value that does not decode is reported and the row keeps its other fields")
    func malformedValue() async throws {
        let server = FakeSyncServer()
        server.write("task", "broken", "title", .string("Fine title"), ts: 3)
        server.write("task", "broken", "due", .object(["date": .number(5)]), ts: 3)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics == [.skippedValue(entity: .task("broken"), field: "due")])
        #expect(await engine.diagnostics() == [.skippedValue(entity: .task("broken"), field: "due")])
        let task = try #require(try await device.store.task("broken"))
        #expect(task.title == "Fine title")
        #expect(task.due == nil)
    }

    @Test("Pulled ops of a server-reserved device are re-sent under this device's ID after a restore")
    func reservedDevice() async throws {
        let server = FakeSyncServer()
        let empty = server.backup()
        server.write("task", "t", "title", .string("By a rule"), ts: 3, device: "rule:weekly")
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        server.restore(empty, generation: "generation-2")
        await device.engine(server).sync()
        let resent = try #require(server.requests.last(where: { !$0.ops.isEmpty })?.ops.first)
        #expect(resent.device == "opentodo-apple:device-a")
        #expect(resent.ts == 3)
    }

    @Test("Recurrence bookkeeping and note documents are read into the row, never sent (#77)")
    func serverFacts() async throws {
        let server = FakeSyncServer()
        server.write("task", "series", "title", .string("Water plants"), ts: 1)
        server.write("task", "series", "recurrence", .string("every day"), ts: 1)
        server.write("task", "series", "notes_doc", .string("ydoc:v1:AQID"), ts: 1)
        server.write("task", "record", "title", .string("Water plants"), ts: 1)
        server.write("task", "record", "series_id", .string("series"), ts: 1)
        server.write("task", "record", "occurrence_date", .string("2026-03-10"), ts: 1)
        server.write("task", "record", "skipped", .bool(true), ts: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()

        let rows = Dictionary(uniqueKeysWithValues: try await device.tasks().map { ($0.id, $0) })
        #expect(rows["series"]?.serverFacts == TaskServerFacts(recurrence: "every day", hasNoteDocument: true))
        #expect(
            rows["record"]?.serverFacts
                == TaskServerFacts(
                    seriesID: "series", occurrenceDate: CalendarDay(year: 2026, month: 3, day: 10), isSkipped: true))

        // A fact cleared elsewhere is cleared here; a pull alone never sends anything.
        server.write("task", "series", "recurrence", .null, ts: 2)
        server.write("task", "series", "notes_doc", .string(""), ts: 2)
        await engine.sync()
        #expect(try await device.tasks().first { $0.id == "series" }?.serverFacts == TaskServerFacts.none)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty })
    }

    @Test("The WP-27 catch-up derives sections and labels and leaves back-filled task facts alone (#77)")
    func catchUpKeepsTaskFacts() async throws {
        let device = Device("opentodo-apple:device-a")
        let facts = TaskServerFacts(recurrence: "every day", hasNoteDocument: true)
        // As left by migration v5 on a store that kept section and label registers without rows.
        _ = try await device.store.write { tx in
            for (entity, field, value) in [
                (EntityRef.task("series"), "title", #""Water plants""#), (.task("series"), "recurrence", #""every day""#),
                (.task("series"), "notes_doc", #""ydoc:v1:AQID""#), (.section("s"), "name", #""Kitchen""#),
                (.section("s"), "project_id", #""p""#), (.label("l"), "name", #""Errands""#),
            ] {
                _ = try tx.recordFieldRegister(
                    FieldRegister(entity: entity, field: field, value: Data(value.utf8), ts: 5, device: "web-device"))
            }
            try tx.upsertTask(TaskItem(id: "series", title: "Water plants", createdAt: .now, serverFacts: facts))
        }
        let server = FakeSyncServer()

        let report = await device.engine(server).sync()

        #expect(report.diagnostics.isEmpty)
        #expect(try await device.store.sectionsSnapshot("p").map(\.name) == ["Kitchen"])
        #expect(try await device.store.labelsSnapshot().map(\.name) == ["Errands"])
        #expect(try await device.tasks().first { $0.id == "series" }?.serverFacts == facts)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty })
    }
}
