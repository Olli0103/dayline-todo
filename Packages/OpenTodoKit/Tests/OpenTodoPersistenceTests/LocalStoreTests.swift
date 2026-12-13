import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Behaviour every ``LocalStore`` must have. Runs against the in-memory store and the
/// SQLite store (in memory and on disk).
@Suite("LocalStore")
struct LocalStoreTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar

    // MARK: Queries

    @Test("Today, Inbox, Projects and Project queries return the fixture results", arguments: StoreKind.allCases)
    func fixtureQueries(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))

        let today = try await store.todaySnapshot(now: now, calendar: calendar)
        #expect(
            today.overdue.map(\.id)
                == [T.electricityBill.en, T.renewPassport.en, T.cancelMembership.en, T.expenseReport.en])
        #expect(
            today.today.map(\.id)
                == [
                    T.callPlumber.en, T.standUpNotes.en, T.longTitle.en, T.tokyoCall.en, T.returnContract.en,
                    T.summerParty.en,
                ])
        #expect(today.evening.map(\.id) == [T.packGymBag.en, T.callParents.en])

        #expect(try await store.inboxSnapshot().map(\.id) == [T.buyMilk.en, T.weekendIdeas.en, T.printPhotos.en])
        #expect(try await store.projectsSnapshot().count == 4)
        let home = Fixtures.SampleProject.home.id(.english)
        #expect(
            try await store.projectSnapshot(home).map(\.id)
                == [
                    T.longTitle.en, T.labelBoxes.en, T.renewPassport.en, T.packGymBag.en, T.cancelMembership.en,
                    T.paintShed.en,
                ])
        #expect(try await store.projectSnapshot(Fixtures.SampleProject.garden.id(.english)) == [])
        #expect(try await store.projectSnapshot("unknown") == [])

        // Stored rows read back unchanged (the sync state is derived: synced).
        for task in Fixtures.sample(.english).tasks {
            #expect(try await store.task(task.id) == task)
        }
    }

    @Test("Search ignores case and diacritics, matches notes and word starts, open tasks first",
          arguments: StoreKind.allCases)
    func search(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.german))
        #expect(try await store.searchSnapshot("KÜCHE").map(\.id) == [T.callPlumber.de])
        #expect(try await store.searchSnapshot("kuche").map(\.id) == [T.callPlumber.de])
        #expect(try await store.searchSnapshot("flohmarkt").map(\.id) == [T.weekendIdeas.de])
        #expect(try await store.searchSnapshot("wasser tropf").map(\.id) == [T.callPlumber.de])
        #expect(try await store.searchSnapshot("   ").isEmpty)
        #expect(try await store.searchSnapshot("?!").isEmpty)
        #expect(try await store.searchSnapshot("\"").isEmpty)

        let english = try kind.make()
        try await seed(english, Fixtures.sample(.english))
        let results = try await english.searchSnapshot("the")
        #expect(results.count > 2)
        #expect(results.last?.id == T.waterPlants.en)
        #expect(results.last?.isCompleted == true)
        #expect(results.dropLast().allSatisfy { !$0.isCompleted })
    }

    @Test("A deleted project hides the project and its tasks; restoring shows them again",
          arguments: StoreKind.allCases)
    func projectTombstone(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let work = Fixtures.SampleProject.work.id(.english)
        try await store.applyServerChanges(ServerChanges(
            projectTombstones: [ProjectTombstone(projectID: work, deletedAt: now)], cursor: 1))
        #expect(try await store.projectsSnapshot().count == 3)
        #expect(try await store.projectSnapshot(work) == [])
        let today = try await store.todaySnapshot(now: now, calendar: calendar)
        #expect(!today.overdue.contains { $0.id == T.expenseReport.en })
        #expect(try await store.searchSnapshot("expense").isEmpty)

        try await store.applyServerChanges(ServerChanges(
            projectTombstones: [ProjectTombstone(projectID: work, deletedAt: nil)], cursor: 2))
        #expect(try await store.projectsSnapshot().count == 4)
        #expect(try await store.searchSnapshot("expense").map(\.id) == [T.expenseReport.en])
    }

    // MARK: Local changes

    @Test("A local change writes the row and enqueues its ops together", arguments: StoreKind.allCases)
    func localChange(kind: StoreKind) async throws {
        let store = try kind.make()
        let task = TaskItem(id: "t1", title: "Buy oat milk", createdAt: now)
        let ops = [
            LocalOp(entity: .task("t1"), field: "title", value: json("\"Buy oat milk\"")),
            LocalOp(entity: .task("t1"), field: "priority", value: json("4")),
        ]
        let enqueued = try await store.applyLocalChange(
            LocalChange(commandID: "c1", tasks: [task], ops: ops, now: now))

        #expect(enqueued.map(\.id) == ops.map(\.id))
        #expect(try await store.task("t1")?.syncState == .notSynced)
        #expect(try await store.inboxSnapshot().map(\.id) == ["t1"])
        let stored = try await store.pendingOps(.sendable, limit: nil)
        #expect(stored == enqueued)
        let checkpoint = try await store.syncCheckpoint()
        #expect(stored.allSatisfy { $0.device == checkpoint.deviceID && $0.commandID == "c1" })
        #expect(stored.allSatisfy { $0.ts == now.unixMilliseconds && $0.value.count > 0 })
        #expect(checkpoint.clock.last == now.unixMilliseconds)
        #expect(try await store.outboxSummary().pendingChangeCount == 1)
        #expect(try await store.outboxSummary().sendableOpCount == 2)
    }

    @Test("A failing step rolls back both the row and the op", arguments: StoreKind.allCases)
    func localChangeIsAtomic(kind: StoreKind) async throws {
        let faults = FaultSwitch()
        let store = try kind.make(faults: faults)
        let original = TaskItem(id: "t1", title: "Original", createdAt: now)
        let existingOp = LocalOp(entity: .task("t1"), field: "title", value: json("\"Original\""))
        try await store.applyLocalChange(LocalChange(commandID: "c1", tasks: [original], ops: [existingOp], now: now))
        let before = try await StoreDump(store, taskIDs: ["t1", "t2"])

        var edited = original
        edited.title = "Edited"
        let created = TaskItem(id: "t2", title: "New", createdAt: now)
        let change = LocalChange(
            commandID: "c2",
            tasks: [edited, created],
            ops: [LocalOp(entity: .task("t1"), field: "title", value: json("\"Edited\""))],
            now: now.addingTimeInterval(60)
        )

        // A crash after the rows were written, before the op was enqueued.
        for step in [WriteStep.localRowsWritten, .localOpsEnqueued] {
            faults.fail(at: step)
            await #expect(throws: SimulatedCrash(step: step)) { try await store.applyLocalChange(change) }
            #expect(try await StoreDump(store, taskIDs: ["t1", "t2"]) == before)
        }
        faults.fail(at: nil)

        // An op ID that is already in the outbox fails the whole change.
        var duplicate = change
        duplicate.ops = [LocalOp(id: existingOp.id, entity: .task("t1"), field: "title", value: json("\"Edited\""))]
        await #expect(throws: LocalStoreError.duplicateOpID(existingOp.id)) {
            try await store.applyLocalChange(duplicate)
        }
        // So does the same op ID twice in one change.
        let twice = LocalOp(entity: .task("t1"), field: "title", value: json("\"Edited\""))
        duplicate.ops = [twice, twice]
        await #expect(throws: LocalStoreError.duplicateOpID(twice.id)) {
            try await store.applyLocalChange(duplicate)
        }
        #expect(try await StoreDump(store, taskIDs: ["t1", "t2"]) == before)

        // Without a fault the same change applies completely.
        try await store.applyLocalChange(change)
        #expect(try await store.task("t1")?.title == "Edited")
        #expect(try await store.task("t2") != nil)
        #expect(try await store.pendingOps(.all, limit: nil).count == 2)
    }

    @Test("Ops are listed in the order they were enqueued, with increasing clock times",
          arguments: StoreKind.allCases)
    func outboxOrder(kind: StoreKind) async throws {
        let store = try kind.make()
        var expected: [OpID] = []
        // The device clock goes backwards on the third change: the clock still increases.
        let times = [now, now.addingTimeInterval(1), now.addingTimeInterval(-3_600), now.addingTimeInterval(2)]
        for (index, time) in times.enumerated() {
            let ops = (0..<3).map { field in
                LocalOp(entity: .task(TaskID("t\(index)")), field: "f\(field)", value: json("\(field)"))
            }
            expected += ops.map(\.id)
            try await store.applyLocalChange(LocalChange(commandID: CommandID("c\(index)"), ops: ops, now: time))
        }
        let listed = try await store.pendingOps(.sendable, limit: nil)
        #expect(listed.map(\.id) == expected)
        #expect(zip(listed, listed.dropFirst()).allSatisfy { $0.sequence < $1.sequence && $0.ts <= $1.ts })
        let distinctTimes = Set(listed.map(\.ts))
        #expect(distinctTimes.count == 4)
        #expect(try await store.pendingOps(.sendable, limit: 4).map(\.id) == Array(expected.prefix(4)))
        #expect(try await store.pendingOps(.command("c1"), limit: nil).map(\.id) == Array(expected[3..<6]))
        #expect(try await store.pendingOps(.entity(.task("t2")), limit: nil).map(\.id) == Array(expected[6..<9]))

        // Acknowledging the first ops keeps the order of the rest; new ops go last.
        try await store.acknowledgeOps(Array(expected.prefix(3)))
        let late = LocalOp(entity: .task("t9"), field: "title", value: json("\"Late\""))
        try await store.applyLocalChange(LocalChange(ops: [late], now: now))
        let after = try await store.pendingOps(.sendable, limit: nil)
        #expect(after.map(\.id) == Array(expected.dropFirst(3)) + [late.id])
        #expect(after.last!.sequence > listed.last!.sequence)
        #expect(try await store.outboxSummary().pendingChangeCount == 4)
    }

    @Test("Undo of an unsent command cancels its ops and reverts the row in one step",
          arguments: StoreKind.allCases)
    func cancelUnsentOps(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let task = try #require(await store.task(T.buyMilk.en))
        var completed = task
        completed.completedAt = now
        let op = LocalOp(entity: .task(task.id), field: "completed_at", value: json("\(now.unixMilliseconds)"))
        try await store.applyLocalChange(LocalChange(commandID: "complete", tasks: [completed], ops: [op], now: now))
        #expect(try await store.inboxSnapshot().contains { $0.id == task.id } == false)

        // Undo before sending: the op disappears, nothing is sent.
        try await store.applyLocalChange(LocalChange(commandID: "undo", tasks: [task], cancelling: "complete", now: now))
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await store.task(task.id) == task)
        #expect(try await store.inboxSnapshot().contains { $0.id == task.id })

        // Once sent, the op can no longer be cancelled: the undo fails and changes nothing.
        let again = LocalOp(entity: .task(task.id), field: "completed_at", value: json("\(now.unixMilliseconds)"))
        try await store.applyLocalChange(LocalChange(commandID: "complete2", tasks: [completed], ops: [again], now: now))
        try await store.markOpsSent([again.id])
        let before = try await StoreDump(store, taskIDs: [task.id])
        await #expect(throws: LocalStoreError.commandNotCancellable("complete2")) {
            try await store.applyLocalChange(LocalChange(tasks: [task], cancelling: "complete2", now: now))
        }
        #expect(try await StoreDump(store, taskIDs: [task.id]) == before)
        await #expect(throws: LocalStoreError.commandNotCancellable("unknown")) {
            try await store.cancelUnsentOps(of: "unknown")
        }
    }

    @Test("The task's sync state follows its ops: pending, failed, rejected, synced",
          arguments: StoreKind.allCases)
    func syncStates(kind: StoreKind) async throws {
        let store = try kind.make()
        let task = TaskItem(id: "t1", title: "Task", createdAt: now)
        let op = LocalOp(entity: .task("t1"), field: "title", value: json("\"Task\""))
        try await store.applyLocalChange(LocalChange(commandID: "c1", tasks: [task], ops: [op], now: now))
        #expect(try await store.task("t1")?.syncState == .notSynced)

        try await store.markOpsFailed([op.id], error: .offline)
        #expect(try await store.task("t1")?.syncState == .failed(.offline))
        #expect(try await store.pendingOps(.sendable, limit: nil).isEmpty)
        #expect(try await store.outboxSummary() == OutboxSummary(pendingChangeCount: 1, failedChangeCount: 1))

        try await store.retryFailedOps()
        #expect(try await store.pendingOps(.sendable, limit: nil).map(\.id) == [op.id])
        #expect(try await store.task("t1")?.syncState == .notSynced)

        try await store.markOpsRejected([OpRejection(opID: op.id, reason: "forbidden")])
        #expect(try await store.task("t1")?.syncState == .rejected(reason: "forbidden"))
        #expect(try await store.outboxSummary().rejectedChangeCount == 1)

        // A new edit of the task supersedes the refusal.
        let next = LocalOp(entity: .task("t1"), field: "title", value: json("\"Task 2\""))
        try await store.applyLocalChange(LocalChange(commandID: "c2", ops: [next], now: now))
        #expect(try await store.pendingOps(.all, limit: nil).map(\.id) == [next.id])

        try await store.acknowledgeOps([next.id])
        #expect(try await store.task("t1")?.syncState == .synced)
        #expect(try await store.outboxSummary() == OutboxSummary())
        let register = try #require(await store.fieldRegisters().first)
        #expect(register.field == "title" && register.value == next.value)
    }

    // MARK: Server changes

    /// One exchange's result: an ack, a pulled task, a purge and a new cursor.
    private func exchange(acking ack: OpID, purging purged: TaskID) -> ServerChanges {
        ServerChanges(
            acknowledged: [ack],
            ops: [ReceivedOp(id: "server-op-1", entity: .task("pulled"), field: "title",
                             value: json("\"Pulled\""), ts: now.unixMilliseconds + 5_000, device: "other-device")],
            tasks: [TaskItem(id: "pulled", title: "Pulled", createdAt: now)],
            purged: [.task(purged)],
            cursor: 42,
            generation: "gen-1",
            syncedAt: now
        )
    }

    @Test("A crash at any step of applying server changes leaves the store unchanged; re-applying is harmless",
          arguments: StoreKind.allCases)
    func serverChangesAreAtomic(kind: StoreKind) async throws {
        let faults = FaultSwitch()
        let store = try kind.make(faults: faults)
        try await seed(store, Fixtures.sample(.english))
        let sent = LocalOp(entity: .task(T.buyMilk.en), field: "title", value: json("\"Buy milk\""))
        let doomed = LocalOp(entity: .task(T.weekendIdeas.en), field: "title", value: json("\"Ideas\""))
        try await store.applyLocalChange(LocalChange(commandID: "c1", ops: [sent, doomed], now: now))
        let changes = exchange(acking: sent.id, purging: T.weekendIdeas.en)
        let ids: [TaskID] = [T.buyMilk.en, T.weekendIdeas.en, "pulled"]
        let before = try await StoreDump(store, taskIDs: ids)

        for step in [WriteStep.serverAcksApplied, .serverRowsWritten, .serverPurgesApplied, .serverCursorAdvanced] {
            faults.fail(at: step)
            await #expect(throws: SimulatedCrash(step: step)) { try await store.applyServerChanges(changes) }
            #expect(try await StoreDump(store, taskIDs: ids) == before, "crash at \(step)")
        }
        faults.fail(at: nil)

        try await store.applyServerChanges(changes)
        let after = try await StoreDump(store, taskIDs: ids)
        #expect(after.tasks.map(\.id) == [T.buyMilk.en, "pulled"])
        #expect(after.ops.isEmpty)  // acked op removed, purged entity's op removed
        #expect(after.checkpoint.cursor == 42)
        #expect(after.checkpoint.generation == "gen-1")
        #expect(after.checkpoint.lastSyncedAt == now)
        #expect(after.checkpoint.clock.last == now.unixMilliseconds + 5_000)
        #expect(Set(after.registers.map(\.entity)) == [.task(T.buyMilk.en), .task("pulled")])

        // A replay of the same exchange (crash after commit, before the caller moved on).
        try await store.applyServerChanges(changes)
        #expect(try await StoreDump(store, taskIDs: ids) == after)
    }

    @Test("Pulled ops keep the winning register; acks of older values do not overwrite newer ones",
          arguments: StoreKind.allCases)
    func winnerRule(kind: StoreKind) async throws {
        let store = try kind.make()
        let entity = EntityRef.task("t1")
        func op(_ ts: Int64, _ device: String, _ value: String) -> ReceivedOp {
            ReceivedOp(id: .generate(), entity: entity, field: "title", value: json(value), ts: ts, device: device)
        }
        try await store.applyServerChanges(ServerChanges(ops: [op(100, "b", "\"B\"")], cursor: 1))
        try await store.applyServerChanges(ServerChanges(ops: [op(99, "z", "\"older\"")], cursor: 2))
        #expect(try await store.fieldRegisters().first?.value == json("\"B\""))
        try await store.applyServerChanges(ServerChanges(ops: [op(100, "a", "\"tie-lower\"")], cursor: 3))
        #expect(try await store.fieldRegisters().first?.value == json("\"B\""))
        try await store.applyServerChanges(ServerChanges(ops: [op(100, "c", "\"tie-higher\"")], cursor: 4))
        #expect(try await store.fieldRegisters().first?.value == json("\"tie-higher\""))
        #expect(try await store.syncCheckpoint().clock.last == 100)
    }

    @Test("Cursor and generation are stored; regressions and new generations are refused",
          arguments: StoreKind.allCases)
    func cursorAndGeneration(kind: StoreKind) async throws {
        let store = try kind.make()
        let initial = try await store.syncCheckpoint()
        #expect(initial.cursor == 0 && initial.generation == nil)
        #expect(!initial.deviceID.isEmpty && initial.deviceID.utf8.count <= 64)

        let pulled = ReceivedOp(id: "p1", entity: .task("t1"), field: "title", value: json("\"T\""),
                                ts: 500, device: "other")
        try await store.applyServerChanges(ServerChanges(ops: [pulled], cursor: 10, generation: "g1"))
        let local = LocalOp(entity: .task("t1"), field: "priority", value: json("1"))
        try await store.applyLocalChange(LocalChange(ops: [local], now: Date(unixMilliseconds: 100)))
        #expect(try await store.pendingOps(.all, limit: nil).first?.ts == 501)

        await #expect(throws: LocalStoreError.cursorRegressed(stored: 10, received: 9)) {
            try await store.applyServerChanges(ServerChanges(cursor: 9, generation: "g1"))
        }
        await #expect(throws: LocalStoreError.generationChanged(stored: "g1", received: "g2")) {
            try await store.applyServerChanges(ServerChanges(cursor: 11, generation: "g2"))
        }
        #expect(try await store.syncCheckpoint().cursor == 10)

        // New generation: registers re-emitted with their old clock, outbox kept, cursor 0.
        let reemitted = try await store.resetForNewGeneration("g2", now: now)
        #expect(reemitted.count == 1)
        #expect(reemitted[0].id != pulled.id)
        #expect(reemitted[0].ts == 500 && reemitted[0].device == "other" && reemitted[0].value == pulled.value)
        let outbox = try await store.pendingOps(.sendable, limit: nil)
        #expect(outbox.map(\.id) == [local.id, reemitted[0].id])
        let checkpoint = try await store.syncCheckpoint()
        #expect(checkpoint.cursor == 0 && checkpoint.generation == "g2")
        #expect(checkpoint.deviceID == initial.deviceID)

        try await store.applyServerChanges(ServerChanges(cursor: 3, generation: "g2"))
        #expect(try await store.syncCheckpoint().cursor == 3)

        try await store.setClockOffset(-2_500)
        #expect(try await store.syncCheckpoint().clock.offset == -2_500)
    }

    @Test("A purge removes the rows, registers and pending ops of the entity", arguments: StoreKind.allCases)
    func purge(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let garden = Fixtures.SampleProject.garden.id(.english)
        let keep = LocalOp(entity: .task(T.buyMilk.en), field: "title", value: json("\"Milk\""))
        let gone = LocalOp(entity: .task(T.callPlumber.en), field: "title", value: json("\"Plumber\""))
        let goneProject = LocalOp(entity: .project(garden), field: "name", value: json("\"Garden\""))
        try await store.applyLocalChange(LocalChange(ops: [keep, gone, goneProject], now: now))
        try await store.applyServerChanges(ServerChanges(
            ops: [ReceivedOp(id: "r", entity: .task(T.callPlumber.en), field: "title", value: json("\"x\""),
                             ts: 1, device: "d")],
            cursor: 1))

        try await store.applyServerChanges(ServerChanges(
            purged: [.task(T.callPlumber.en), .project(garden), EntityRef(kind: "label", id: "l1")], cursor: 2))
        #expect(try await store.task(T.callPlumber.en) == nil)
        #expect(try await store.projectsSnapshot().contains { $0.id == garden } == false)
        #expect(try await store.pendingOps(.all, limit: nil).map(\.id) == [keep.id])
        #expect(try await store.fieldRegisters().isEmpty)
        #expect(try await store.searchSnapshot("plumber").isEmpty)
        let today = try await store.todaySnapshot(now: now, calendar: calendar)
        #expect(!today.today.contains { $0.id == T.callPlumber.en })
    }

    // MARK: Drafts

    @Test("Drafts survive until the change that consumes them is stored", arguments: StoreKind.allCases)
    func drafts(kind: StoreKind) async throws {
        let store = try kind.make()
        let draft = try Draft.quickAdd(TaskDraft(title: "  Call mum  "), id: "d1", at: now)
        try await store.saveDraft(draft)
        try await store.saveDraft(Draft(id: "d2", kind: .ramble, payload: json("{}"), createdAt: now.addingTimeInterval(1)))
        #expect(try await store.drafts().map(\.id) == ["d1", "d2"])
        #expect(try await store.drafts().first?.taskDraft().title == "  Call mum  ")

        let task = TaskItem(draft: try draft.taskDraft(), id: "t1", createdAt: now)
        let op = LocalOp(entity: .task("t1"), field: "title", value: json("\"Call mum\""))
        try await store.applyLocalChange(LocalChange(tasks: [task], ops: [op], removingDrafts: ["d1"], now: now))
        #expect(try await store.drafts().map(\.id) == ["d2"])
        try await store.removeDraft("d2")
        #expect(try await store.drafts().isEmpty)
    }

    // MARK: Observation

    @Test("Observed queries yield the current snapshot and every committed change", arguments: StoreKind.allCases)
    func observation(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let fixedNow = now
        let today = store.observeToday(calendar: calendar, now: { fixedNow })
        let inbox = store.observeInbox()
        let outbox = store.observeOutbox()
        let search = store.observeSearch("plumber")
        let project = store.observeProject(Fixtures.SampleProject.home.id(.english))
        let projects = store.observeProjects()

        #expect(await value(from: today)?.today.first?.id == T.callPlumber.en)
        #expect(await value(from: inbox)?.count == 3)
        #expect(await value(from: outbox) == OutboxSummary())
        #expect(await value(from: search)?.map(\.id) == [T.callPlumber.en])
        #expect(await value(from: project)?.count == 6)
        #expect(await value(from: projects)?.count == 4)

        var plumber = try #require(await store.task(T.callPlumber.en))
        plumber.completedAt = now
        let op = LocalOp(entity: .task(plumber.id), field: "completed_at", value: json("1"))
        try await store.applyLocalChange(LocalChange(commandID: "c1", tasks: [plumber], ops: [op], now: now))

        let updated = await value(from: today) { !$0.today.contains { $0.id == T.callPlumber.en } }
        #expect(updated?.today.count == 5)
        let summary = await value(from: outbox) { $0.pendingChangeCount == 1 }
        #expect(summary?.sendableOpCount == 1)
        let found = await value(from: search) { $0.first?.isCompleted == true }
        #expect(found?.first?.syncState == .notSynced)

        let newTask = TaskItem(id: "new", title: "New inbox task", createdAt: now)
        try await store.write { try $0.upsertTask(newTask) }
        let grown = await value(from: inbox) { $0.count == 4 }
        #expect(grown?.last?.id == "new")
    }

    @Test("A transaction closure that throws changes nothing", arguments: StoreKind.allCases)
    func throwingTransaction(kind: StoreKind) async throws {
        struct Abort: Error {}
        let store = try kind.make()
        await #expect(throws: Abort.self) {
            try await store.write { tx in
                try tx.upsertTask(TaskItem(id: "t1", title: "x", createdAt: now))
                try tx.enqueue([LocalOp(entity: .task("t1"), field: "title", value: json("\"x\""))],
                               commandID: nil, now: now)
                try tx.saveDraft(Draft(kind: .ramble, payload: json("{}"), createdAt: now))
                throw Abort()
            }
        }
        #expect(try await store.task("t1") == nil)
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await store.drafts().isEmpty)
        #expect(try await store.syncCheckpoint().clock.last == 0)
    }

    // MARK: Performance

    @Test("Today over 2,000 fixture tasks", arguments: StoreKind.allCases)
    func todayPerformance(kind: StoreKind) async throws {
        let store = try kind.make()
        let data = Fixtures.largeTaskList(count: 2_000)
        try await seed(store, data)
        // Some pending ops, as on a device that was offline for a while.
        let ops = data.tasks.prefix(200).map {
            LocalOp(entity: .task($0.id), field: "title", value: json("\"x\""))
        }
        try await store.applyLocalChange(LocalChange(ops: Array(ops), now: now))

        _ = try await store.todaySnapshot(now: now, calendar: calendar)  // warm-up
        let clock = ContinuousClock()
        var best = Duration.seconds(60)
        var result = TodayBuckets()
        for _ in 0..<5 {
            let elapsed = try await clock.measure {
                result = try await store.todaySnapshot(now: now, calendar: calendar)
            }
            best = min(best, elapsed)
        }
        let expected = TodayBucketing.buckets(for: data.tasks, now: now, calendar: calendar)
        #expect(result.overdue.map(\.id) == expected.overdue.map(\.id))
        #expect(result.today.map(\.id) == expected.today.map(\.id))
        // The product target (16 ms on a recent iPhone simulator, release build) is
        // measured on the Mac. Here only a generous bound guards against regressions
        // such as a full table scan per task.
        print("Today over 2,000 tasks, \(kind): best of 5 = \(best)")
        #expect(best < .milliseconds(500))
    }
}
