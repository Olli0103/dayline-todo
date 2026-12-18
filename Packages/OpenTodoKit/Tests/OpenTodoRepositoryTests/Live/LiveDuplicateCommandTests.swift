import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Two callers with one command ID: a double tap, two windows, a repeated delivery.
/// The first caller's write or request is held (``Hold``) while the second comes in; then
/// it goes on or fails. Neither caller learns of success before the change is written,
/// both learn the same outcome, and the command is written once, with one undo.
@Suite("LiveRepository: one result per command ID", .timeLimit(.minutes(1)))
struct LiveDuplicateCommandTests {
    private struct WriteFailed: Error, Equatable {}

    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    /// Waits until `count` callers that were not cancelled wait for the run of `id`. A
    /// cancelled caller leaves once its cancellation handler ran. Stops at the time limit.
    private func waiters(_ count: Int, of id: CommandID, on repository: LiveRepository) async throws {
        while await (repository.runningCommands[id]?.waiterCount ?? 0) != count {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    private func create(_ id: CommandID, clock: TestClock) -> Command {
        .create(id: id, task: TaskItem(id: "task-1", title: "Once", createdAt: clock.now))
    }

    @Test("A duplicate waits for a write that fails, and the command can be tried again", arguments: StoreKind.allCases)
    func failedWrite(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        let command = create("command-1", clock: h.clock)

        await store.hold.arm()
        let first = Task { try await repository.perform(command) }
        try await store.hold.reached()
        let second = Task { try await repository.perform(command) }
        // Both wait while the write is held: the second did not return early.
        try await waiters(2, of: "command-1", on: repository)
        await store.hold.release(failing: WriteFailed())

        for result in [await first.result, await second.result] {
            #expect(throws: WriteFailed()) { try result.get() }
        }
        #expect(try await h.store.pendingOps(.command("command-1"), limit: nil).isEmpty)
        #expect(try await h.task("task-1") == nil)
        await #expect(throws: CommandError.unknownCommand("command-1")) { try await repository.undo("command-1") }
        #expect(await repository.runningCommands.isEmpty)

        // The ID is free again: a new try writes the command once, with one undo.
        #expect(try await repository.perform(command) == "command-1")
        #expect(try await repository.perform(command) == "command-1")
        #expect(try await h.store.pendingOps(.command("command-1"), limit: nil).count == 12)
        _ = try await repository.undo("command-1")
        await #expect(throws: CommandError.alreadyUndone("command-1")) { try await repository.undo("command-1") }
        #expect(try await h.task("task-1")?.isDeleted != false)
    }

    @Test("A duplicate of a slow write gets the ID once the change is written", arguments: StoreKind.allCases)
    func delayedWrite(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        let command = create("command-1", clock: h.clock)

        await store.hold.arm()
        let first = Task { try await repository.perform(command) }
        try await store.hold.reached()
        let second = Task { try await repository.perform(command) }
        try await waiters(2, of: "command-1", on: repository)
        #expect(try await h.store.pendingOps(.command("command-1"), limit: nil).isEmpty)
        // Nothing to undo before the change is written.
        await #expect(throws: CommandError.unknownCommand("command-1")) { try await repository.undo("command-1") }
        await store.hold.release()

        #expect(try await first.value == "command-1")
        #expect(try await second.value == "command-1")
        #expect(try await h.store.pendingOps(.command("command-1"), limit: nil).count == 12)
        #expect(try await h.task("task-1")?.title == "Once")
        #expect(await repository.runningCommands.isEmpty)
        _ = try await repository.undo("command-1")
        await #expect(throws: CommandError.alreadyUndone("command-1")) { try await repository.undo("command-1") }
    }

    @Test("Cancelling one caller cancels neither the write nor the other caller's wait", arguments: StoreKind.allCases)
    func oneCallerCancelled(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        let command = create("command-1", clock: h.clock)

        await store.hold.arm()
        let first = Task { try await repository.perform(command) }
        try await store.hold.reached()
        let second = Task { try await repository.perform(command) }
        try await waiters(2, of: "command-1", on: repository)
        first.cancel()
        try await waiters(1, of: "command-1", on: repository)
        // The held write checks for cancellation once let go: it goes on, so the work was
        // not cancelled.
        await store.hold.release()

        // The cancelled caller waits for the result too: the change was written.
        #expect(try await first.value == "command-1")
        #expect(try await second.value == "command-1")
        #expect(try await h.store.pendingOps(.command("command-1"), limit: nil).count == 12)
        #expect(await repository.runningCommands.isEmpty)
        _ = try await repository.undo("command-1")
    }

    @Test(
        "Cancelling every caller cancels the write, and a later call writes the command", arguments: StoreKind.allCases)
    func everyCallerCancelled(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        let command = create("command-1", clock: h.clock)

        await store.hold.arm()
        let first = Task { try await repository.perform(command) }
        try await store.hold.reached()
        let second = Task { try await repository.perform(command) }
        try await waiters(2, of: "command-1", on: repository)
        first.cancel()
        second.cancel()
        try await waiters(0, of: "command-1", on: repository)
        #expect(await repository.runningCommands["command-1"] != nil, "the cancelled write is still held")
        // A caller that comes now was not cancelled: it waits for the cancelled write to end,
        // then writes the command itself (or finds the run gone and writes it at once).
        let third = Task { try await repository.perform(command) }
        await store.hold.release()

        for result in [await first.result, await second.result] {
            #expect(throws: CancellationError.self) { try result.get() }
        }
        #expect(try await third.value == "command-1")
        #expect(try await h.store.pendingOps(.command("command-1"), limit: nil).count == 12)
        #expect(await repository.runningCommands.isEmpty)
        _ = try await repository.undo("command-1")
        await #expect(throws: CommandError.alreadyUndone("command-1")) { try await repository.undo("command-1") }
    }

    // MARK: - Repeating series (issue #221)

    /// A weekly series due today, pulled through `store` by a repository that sends through
    /// `transport`.
    private func series(
        _ h: Harness, store: (any LocalStore)? = nil, transport: (any HTTPTransport)? = nil
    ) async throws -> (LiveRepository, TaskItem) {
        let series = TaskItem(id: "series", title: "Synthetic bins", due: .allDay(Self.today), createdAt: h.clock.now)
        h.server.seedSeries(series, next: [Self.today.adding(days: 7), Self.today.adding(days: 14)])
        let repository = h.repository(store: store, transport: transport)
        await repository.refresh()
        let seen = try #require(try await h.task("series"))
        #expect(seen.isRecurring)
        return (repository, seen)
    }

    private func completionsSent(_ h: Harness) -> Int {
        h.server.requests.filter { $0.hasSuffix("/complete") }.count
    }

    @Test("A duplicate completion of a series waits for its request, which fails, and can be tried again")
    func seriesRequestFails() async throws {
        let h = try await Harness(.inMemory)
        let transport = HeldOccurrences(server: h.server)
        let (repository, seen) = try await series(h, transport: transport)
        let command = Command.complete(seen, at: h.clock.now)

        await transport.hold.arm()
        let first = Task { try await repository.perform(command) }
        try await transport.hold.reached()
        let second = Task { try await repository.perform(command) }
        try await waiters(2, of: command.id, on: repository)
        h.server.update { $0.refuseOccurrences = (403, "forbidden") }
        await transport.hold.release()

        for result in [await first.result, await second.result] {
            #expect(throws: OpenTodoRefusal.self) { try result.get() }
            #expect((result.error as? OpenTodoRefusal)?.code == .forbidden)
        }
        #expect(completionsSent(h) == 1, "the duplicate sent nothing")
        await #expect(throws: CommandError.unknownCommand(command.id)) { try await repository.undo(command.id) }
        #expect(await repository.runningCommands.isEmpty)
        #expect(await repository.completingOccurrences.isEmpty)

        h.server.update { $0.refuseOccurrences = nil }
        #expect(try await repository.perform(command) == command.id)
        #expect(try await repository.perform(command) == command.id)
        #expect(completionsSent(h) == 2)
        #expect(try await h.task("series")?.due == .allDay(Self.today.adding(days: 7)))
        _ = try await repository.undo(command.id)
        await #expect(throws: CommandError.alreadyUndone(command.id)) { try await repository.undo(command.id) }
        #expect(await repository.completingOccurrences.isEmpty)
    }

    @Test("Duplicates share one series completion during a paged sync", arguments: StoreKind.allCases)
    func duplicateWhilePaging(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let transport = HeldOccurrences(server: h.server)
        let (repository, seen) = try await series(h, transport: transport)
        var edited = seen
        edited.notes = "Only the ferns"
        try await repository.perform(try #require(Command.update(seen, to: edited)))
        let command = Command.complete(edited, at: h.clock.now)

        // The first page acknowledges the edit. The occurrence request must still
        // wait for the other device's second field, even when a duplicate arrives.
        h.server.write("series", "title", .string("New title"), ts: 10)
        h.server.write("series", "title", .string("Final title"), ts: 11)
        h.server.update { $0.pageSize = 1 }
        await transport.syncHold.arm(skipping: 1)
        let first = Task { try await repository.perform(command) }
        try await transport.syncHold.reached()
        let second = Task { try await repository.perform(command) }
        try await waiters(2, of: command.id, on: repository)
        #expect(h.server.task("series")?["description"] == .string("Only the ferns"))
        #expect(try await h.task("series")?.title == "New title")
        #expect(completionsSent(h) == 0)
        h.server.update { $0.pageSize = 1_000 }
        await transport.syncHold.release()

        #expect(try await first.value == command.id)
        #expect(try await second.value == command.id)
        #expect(completionsSent(h) == 1)
        #expect(try await h.task("series")?.title == "Final title")
        #expect(try await h.task("series")?.due == .allDay(Self.today.adding(days: 7)))
        _ = try await repository.undo(command.id)
        await #expect(throws: CommandError.alreadyUndone(command.id)) { try await repository.undo(command.id) }
    }

    @Test("A duplicate completion of a series is held before the series is read, and it is sent once")
    func seriesReservedBeforeFirstSuspension() async throws {
        let h = try await Harness(.inMemory)
        let store = HeldStore(h.store)
        let (repository, seen) = try await series(h, store: store)
        let command = Command.complete(seen, at: h.clock.now)

        // The first write of a series' completion reads which occurrence it completes.
        await store.hold.arm()
        let first = Task { try await repository.perform(command) }
        try await store.hold.reached()
        let second = Task { try await repository.perform(command) }
        try await waiters(2, of: command.id, on: repository)
        #expect(completionsSent(h) == 0)
        await #expect(throws: CommandError.unknownCommand(command.id)) { try await repository.undo(command.id) }
        await store.hold.release()

        #expect(try await first.value == command.id)
        #expect(try await second.value == command.id)
        #expect(completionsSent(h) == 1)
        #expect(try await h.task("series")?.due == .allDay(Self.today.adding(days: 7)))
        #expect(await repository.runningCommands.isEmpty)
        #expect(await repository.completingOccurrences.isEmpty)
        _ = try await repository.undo(command.id)
        await #expect(throws: CommandError.alreadyUndone(command.id)) { try await repository.undo(command.id) }
    }

    // MARK: - Moves across sharing scopes (issue #334) and the Watch

    @Test("A duplicate move across sharing scopes copies the task once", arguments: StoreKind.allCases)
    func moveAcrossScopes(kind: StoreKind) async throws {
        let h = try await Harness(
            kind,
            projects: [
                Project(id: "garden", name: "Garden", position: 1),
                Project(id: "renovation", name: "Renovation", position: 2),
            ], userID: "u-me")
        h.server.update {
            $0.memberships = [
                .object([
                    "projectId": .string("renovation"), "role": .string("editor"), "ownerId": .string("u-alex"),
                    "members": .array([
                        .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                        .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("editor")]),
                    ]),
                ])
            ]
        }
        h.server.seed(TaskItem(id: "own", title: "Own", projectID: "garden", createdAt: h.clock.now))
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        await repository.refresh()
        let own = try #require(try await h.task("own"))
        let move = Command.move(
            id: "move-1", taskID: own.id, from: own.placement, to: TaskPlacement(projectID: "renovation"))

        // The second write is the copy: the move runs as a structure change with its ID.
        await store.hold.arm(skipping: 1)
        let first = Task { try await repository.perform(move) }
        try await store.hold.reached()
        let second = Task { try await repository.perform(move) }
        try await waiters(2, of: "move-1", on: repository)
        await store.hold.release()

        #expect(try await first.value == "move-1")
        #expect(try await second.value == "move-1")
        let ops = try await h.store.pendingOps(.command("move-1"), limit: nil)
        #expect(ops.filter { $0.field == "project_id" }.count == 1, "\(ops.map { "\($0.entity.id) \($0.field)" })")
        #expect(ops.filter { $0.entity == .task("own") && $0.field == "deleted_at" }.count == 1)
        #expect(await repository.runningCommands.isEmpty)
        _ = try await repository.undo("move-1")
        #expect(try await h.task("own")?.isDeleted == false)
        await #expect(throws: CommandError.alreadyUndone("move-1")) { try await repository.undo("move-1") }
    }

    @Test("A command with the ID of a Watch delivery being performed waits for it", arguments: StoreKind.allCases)
    func watchDelivery(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        let command = create("watch-1", clock: h.clock)

        // The first write looks for a receipt; the second is part of the Watch's run.
        await store.hold.arm(skipping: 1)
        let watch = Task { try await repository.performFromWatch(command) }
        try await store.hold.reached()
        let phone = Task { try await repository.perform(command) }
        try await waiters(2, of: "watch-1", on: repository)
        // A second Watch delivery is asked to come again later, as before.
        await #expect(throws: AppError.offline) { try await repository.performFromWatch(command) }
        await store.hold.release()

        #expect(try await watch.value)
        #expect(try await phone.value == "watch-1")
        #expect(try await h.store.pendingOps(.command("watch-1"), limit: nil).count == 12)
        #expect(try await !repository.performFromWatch(command))
        #expect(await repository.runningCommands.isEmpty)
        _ = try await repository.undo("watch-1")
        await #expect(throws: CommandError.alreadyUndone("watch-1")) { try await repository.undo("watch-1") }
    }
}

extension Result {
    fileprivate var error: Failure? {
        guard case let .failure(error) = self else { return nil }
        return error
    }
}
