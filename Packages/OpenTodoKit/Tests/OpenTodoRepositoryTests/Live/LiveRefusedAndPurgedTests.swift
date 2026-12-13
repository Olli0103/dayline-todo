import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #299 through the live repository on both stores: "Keep Server's Version" reads
/// what was refused with the user's values, reminders included, and clears the notice; a
/// task purged with unsent changes leaves a count for a one-time notice, and nothing else.
@Suite("LiveRepository: refused and purged changes")
struct LiveRefusedAndPurgedTests {
    private func task(_ id: TaskID, _ title: String) -> TaskItem {
        TaskItem(id: id, title: title, createdAt: Fixtures.referenceDate)
    }

    @Test("One task's refused change carries the user's values; keeping the server's version clears it",
        arguments: StoreKind.allCases)
    func refusedTaskChange(kind: StoreKind) async throws {
        let original = task("shared-task", "Server title")
        let h = try await Harness(kind, tasks: [original, task("other", "Other")])
        h.server.seed(original)
        h.server.update { state in state.refuse = { $0.field == "title" || $0.field == "deadline" ? "forbidden" : nil } }
        var edited = original
        edited.title = "My title"
        edited.deadline = CalendarDay(year: 2026, month: 3, day: 20)
        edited.priority = 1
        try await h.repository.perform(try #require(Command.update(original, to: edited)))
        await h.repository.flush()

        let change = try #require(try await h.repository.rejectedChange(of: "shared-task"))
        #expect(change.reason == "forbidden")
        #expect(Set(change.fields) == ["title", "deadline"])
        #expect(change.attempted.title == "My title")
        #expect(change.attempted.deadline == CalendarDay(year: 2026, month: 3, day: 20))
        #expect(change.current.title == "Server title")
        #expect(change.current.priority == 1, "the accepted priority is the server's too")
        #expect(change.attemptedReminders.isEmpty)
        #expect(try await h.repository.rejectedChange(of: "other") == nil)

        // The detail's stream sees the notice go away.
        let detail = h.repository.task("shared-task")
        #expect(await firstValue(from: detail) { $0?.syncState == .rejected(reason: "forbidden") } != nil)
        try await h.repository.discardRejectedChanges(of: "shared-task")
        let cleared = await firstValue(from: h.repository.task("shared-task")) { $0?.syncState == .synced }
        #expect(cleared??.title == "Server title")
        #expect(try await h.repository.rejectedChange(of: "shared-task") == nil)
        #expect(h.server.task("shared-task")?["title"] == .string("Server title"), "nothing is sent")
    }

    @Test("A refused reminder change lists the reminder with the user's values", arguments: StoreKind.allCases)
    func refusedReminderChange(kind: StoreKind) async throws {
        let original = task("t", "Task")
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)
        await h.repository.refresh()
        let stored = try #require(try await h.task("t"))
        try await h.repository.perform(
            .addLocationReminder(to: stored, kind: .arrive, reminderID: "r", at: h.clock.now, id: "c1"))
        await h.repository.flush()

        h.server.update { state in
            state.refuse = { $0.entity == "reminder" && $0.field == "radius_m" ? "invalid_reminder" : nil }
        }
        let current = try #require(try await h.store.write { try $0.reminder("r") })
        try await h.repository.perform(
            try #require(Command.changeLocationReminder(current, kind: .leave, radiusMeters: 1_000, id: "c2")))
        await h.repository.flush()

        let change = try #require(try await h.repository.rejectedChange(of: "t"))
        #expect(change.fields.isEmpty)
        #expect(change.reminderFields == ["radius_m"])
        #expect(change.refusedReminderFields["r"] == ["radius_m"])
        let attempted = try #require(change.attemptedReminders.first)
        #expect(attempted.id == "r")
        #expect(attempted.radiusMeters == 1_000, "the user's radius")
        #expect(attempted.kind == .leave, "the accepted kind is the stored one")
        #expect(try await h.store.write { try $0.reminder("r") }?.radiusMeters == 150, "the server's radius")

        try await h.repository.discardRejectedChanges(of: "t")
        #expect(try await h.repository.rejectedChange(of: "t") == nil)
        #expect(try await h.task("t")?.syncState == .synced)
    }

    @Test("A task purged with unsent changes is counted until the notice is dismissed", arguments: StoreKind.allCases)
    func purgeNotice(kind: StoreKind) async throws {
        let edited = task("edited", "Edited offline")
        let clean = task("clean", "Untouched")
        let h = try await Harness(kind, tasks: [edited, clean])
        h.server.seed(edited)
        h.server.seed(clean)
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.purgedUnsentChanges()) == 0)

        h.server.update { $0.network = .offline }
        var changed = edited
        changed.priority = 1
        try await h.repository.perform(try #require(Command.update(edited, to: changed)))
        await h.repository.flush()
        h.server.update { $0.network = .up }
        h.server.purge("task", "edited")
        h.server.purge("task", "clean")
        await h.repository.refresh()

        #expect(try await h.task("edited") == nil, "deleted, as upstream says")
        #expect(try await h.task("clean") == nil)
        #expect(try await h.outbox().isEmpty, "the change is not kept")
        #expect(try await h.repository.unsentChangeCount() == 0)
        let notice = h.repository.purgedUnsentChanges()
        #expect(await firstValue(from: notice) { $0 == 1 } == 1)

        await h.repository.dismissPurgedUnsentChanges()
        #expect(await firstValue(from: h.repository.purgedUnsentChanges()) == 0)
        // Another sync does not bring it back: the task and its changes are gone.
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.purgedUnsentChanges()) == 0)
    }

    @Test("A stream that is open while the notice is dismissed yields 0")
    func purgeNoticeStream() async throws {
        let edited = task("edited", "Edited")
        let h = try await Harness(tasks: [edited])
        h.server.seed(edited)
        await h.repository.refresh()
        var changed = edited
        changed.title = "Changed"
        h.server.update { $0.network = .offline }
        try await h.repository.perform(try #require(Command.update(edited, to: changed)))
        await h.repository.flush()
        h.server.update { $0.network = .up }
        h.server.purge("task", "edited")
        await h.repository.refresh()

        // The stream keeps only the latest value: dismiss once 1 was seen, then wait for 0.
        let notice = h.repository.purgedUnsentChanges()
        let values = Task { () -> [Int] in
            var seen: [Int] = []
            for await value in notice {
                seen.append(value)
                if value == 1 { await h.repository.dismissPurgedUnsentChanges() }
                if value == 0 { break }
            }
            return seen
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(10))
            values.cancel()
        }
        let seen = await values.value
        timeout.cancel()
        #expect(seen == [1, 0])
    }
}
