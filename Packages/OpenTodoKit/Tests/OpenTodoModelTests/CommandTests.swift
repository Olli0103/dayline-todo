import Foundation
import Testing
@testable import OpenTodoModel

private let t0 = Date(timeIntervalSince1970: 1_773_223_200)
private let home = TaskPlacement(projectID: "project-home", sectionID: "section-a")

private let sampleTask = TaskItem(
    id: "task-1",
    title: "Buy milk",
    notes: "Oat milk",
    due: .allDay(year: 2026, month: 3, day: 11),
    priority: 2,
    labelIDs: ["label-errands"],
    projectID: home.projectID,
    sectionID: home.sectionID,
    createdAt: t0.addingTimeInterval(-86_400),
    position: 3_000
)

private let sampleReminder = Reminder(
    id: "reminder-1", taskID: sampleTask.id, kind: .arrive, radiusMeters: 150, createdAt: t0.addingTimeInterval(-3_600))

private let sampleComment = TaskComment(
    id: "comment-1", taskID: sampleTask.id, authorID: "account-a", body: "On it", createdAt: t0.addingTimeInterval(-60))

/// One command of every kind.
private func command(of kind: Command.Kind) -> Command {
    switch kind {
    case .create:
        .create(id: "cmd-create", task: sampleTask)
    case .complete:
        .complete(id: "cmd-complete", taskID: sampleTask.id, completedAt: t0)
    case .uncomplete:
        .uncomplete(id: "cmd-uncomplete", taskID: sampleTask.id, previouslyCompletedAt: t0)
    case .update:
        .update(
            id: "cmd-update",
            taskID: sampleTask.id,
            changes: TaskChanges(
                title: FieldChange(old: "Buy milk", new: "Buy oat milk"),
                notes: FieldChange(old: "Oat milk", new: nil),
                due: FieldChange(
                    old: sampleTask.due,
                    new: .zoned(CalendarDay(year: 2026, month: 3, day: 12), hour: 9,
                                timeZone: TimeZone(identifier: "Europe/Berlin")!)
                ),
                priority: FieldChange(old: 2, new: 1),
                labelIDs: FieldChange(old: ["label-errands"], new: []),
                position: FieldChange(old: 3_000, new: 500)
            )
        )
    case .move:
        .move(id: "cmd-move", taskID: sampleTask.id, from: home,
              to: TaskPlacement(projectID: "project-work", parentID: "task-0"))
    case .delete:
        .delete(id: "cmd-delete", task: sampleTask)
    case .addReminder:
        .addReminder(id: "cmd-add-reminder", reminder: sampleReminder)
    case .updateReminder:
        .updateReminder(
            id: "cmd-update-reminder", taskID: sampleTask.id, reminderID: sampleReminder.id,
            changes: ReminderChanges(
                kind: FieldChange(old: .arrive, new: .leave), radiusMeters: FieldChange(old: 150, new: 1_000),
                dismissedAt: FieldChange(old: nil, new: t0)))
    case .deleteReminder:
        .deleteReminder(id: "cmd-delete-reminder", reminder: sampleReminder)
    case .addComment:
        .addComment(id: "cmd-add-comment", comment: sampleComment)
    case .deleteComment:
        .deleteComment(id: "cmd-delete-comment", comment: sampleComment)
    }
}

@Suite("Command")
struct CommandTests {
    @Test("inverse.inverse == command", arguments: Command.Kind.allCases)
    func inverseIsAnInvolution(kind: Command.Kind) {
        let command = command(of: kind)
        #expect(command.inverse.inverse == command)
        #expect(command.inverse != command)
        #expect(command.inverse.id != command.id)
        #expect(command.inverse.taskID == command.taskID)
    }

    @Test("Each kind inverts to the expected kind")
    func inverseKinds() {
        let expected: [Command.Kind: Command.Kind] = [
            .create: .delete, .delete: .create,
            .complete: .uncomplete, .uncomplete: .complete,
            .update: .update, .move: .move,
            .addReminder: .deleteReminder, .deleteReminder: .addReminder, .updateReminder: .updateReminder,
            .addComment: .deleteComment, .deleteComment: .addComment,
        ]
        for kind in Command.Kind.allCases {
            #expect(command(of: kind).kind == kind)
            #expect(command(of: kind).inverse.kind == expected[kind])
        }
    }

    @Test("Applying a command and then its inverse restores the task", arguments: Command.Kind.allCases)
    func applyThenInverseRestores(kind: Command.Kind) throws {
        let command = command(of: kind)
        if kind.isReminder {
            // A reminder command changes the reminder, never the task.
            #expect(try command.apply(to: sampleTask, at: t0) == sampleTask)
            let before: Reminder? = kind == .addReminder ? nil : sampleReminder
            let after = try #require(try command.applyToReminder(before, at: t0))
            #expect(after != before)
            let restored = try command.inverse.applyToReminder(after, at: t0)
            if kind == .addReminder {
                // Undoing an added reminder leaves a tombstone, as for tasks.
                #expect(restored?.isDeleted == true)
            } else {
                #expect(restored == before)
            }
            return
        }
        if kind.isComment {
            // A comment command changes the comment, never the task.
            #expect(try command.apply(to: sampleTask, at: t0) == sampleTask)
            let before: TaskComment? = kind == .addComment ? nil : sampleComment
            let after = try #require(try command.applyToComment(before, at: t0))
            #expect(after != before)
            let restored = try command.inverse.applyToComment(after, at: t0)
            if kind == .addComment {
                // Undoing an added comment leaves a tombstone, as for tasks.
                #expect(restored?.isDeleted == true)
            } else {
                #expect(restored == before)
            }
            return
        }
        var before: TaskItem? = sampleTask
        if kind == .create { before = nil }
        if kind == .uncomplete { before?.completedAt = t0 }

        let after = try command.apply(to: before, at: t0)
        #expect(after != before)
        let restored = try command.inverse.apply(to: after, at: t0)
        if kind == .create {
            // Undoing a create leaves a tombstone, as on the server.
            #expect(restored.isDeleted)
            #expect(restored.id == sampleTask.id)
        } else {
            #expect(restored == before)
        }
    }

    @Test("Delete writes a tombstone; create over a tombstone restores")
    func tombstones() throws {
        let deleted = try Command.delete(sampleTask, id: "d").apply(to: sampleTask, at: t0)
        #expect(deleted.deletedAt == t0)
        #expect(throws: CommandError.taskNotFound(sampleTask.id)) {
            try Command.complete(sampleTask, at: t0).apply(to: deleted, at: t0)
        }
        let restored = try Command.create(id: "c", task: sampleTask).apply(to: deleted, at: t0)
        #expect(restored == sampleTask)
    }

    @Test("A delete with a time writes that time, whenever it is applied; its undo and redo keep it")
    func deleteWithTime() throws {
        let deletion = t0.addingTimeInterval(-60)
        let command = Command.delete(sampleTask, at: deletion, id: "d")
        let deleted = try command.apply(to: sampleTask, at: t0)
        #expect(deleted.deletedAt == deletion, "Not the time it is applied")
        #expect(command.inverse.inverse == command)
        let restored = try command.inverse.apply(to: deleted, at: t0)
        #expect(restored == sampleTask)
        #expect(try command.inverse.inverse.apply(to: restored, at: t0).deletedAt == deletion, "Redo: the same time")

        // The time is stored with the command (the outbox and the undo log keep commands).
        let decoded = try JSONDecoder().decode(Command.self, from: JSONEncoder().encode(command))
        #expect(decoded == command)
        #expect(try decoded.apply(to: sampleTask, at: t0).deletedAt == deletion)
        // A delete stored before it had a time (`deletedAt` null in its task) uses the time
        // it is applied, as before.
        #expect(try Command.delete(sampleTask, id: "d").apply(to: sampleTask, at: t0).deletedAt == t0)
    }

    @Test("Commands that do not fit the state throw")
    func applyErrors() {
        #expect(throws: CommandError.taskAlreadyExists(sampleTask.id)) {
            try Command.create(id: "c", task: sampleTask).apply(to: sampleTask, at: t0)
        }
        #expect(throws: CommandError.taskNotFound(sampleTask.id)) {
            try Command.complete(id: "c", taskID: sampleTask.id, completedAt: t0).apply(to: nil, at: t0)
        }
    }

    @Test("Builders read old values from the task")
    func builders() throws {
        var completed = sampleTask
        completed.completedAt = t0
        #expect(Command.uncomplete(sampleTask) == nil)
        #expect(Command.uncomplete(completed, id: "u")
            == .uncomplete(id: "u", taskID: sampleTask.id, previouslyCompletedAt: t0))
        #expect(Command.move(sampleTask, to: home) == nil)
        #expect(Command.move(sampleTask, toProject: nil, id: "m")
            == .move(id: "m", taskID: sampleTask.id, from: home, to: .none))
        #expect(Command.update(sampleTask, to: sampleTask) == nil)
        var edited = sampleTask
        edited.priority = 1
        let update = try #require(Command.update(sampleTask, to: edited, id: "e"))
        #expect(try update.apply(to: sampleTask, at: t0) == edited)
    }

    @Test("withID changes only the ID", arguments: Command.Kind.allCases)
    func withID(kind: Command.Kind) {
        let command = command(of: kind)
        let restamped = command.withID("fresh")
        #expect(restamped.id == "fresh")
        #expect(restamped.kind == command.kind)
        #expect(restamped.withID(command.id) == command)
    }

    @Test("CommandID.inverse toggles a suffix and stays well-formed")
    func commandIDInverse() {
        let id = CommandID.generate()
        #expect(id.inverse != id)
        #expect(id.inverse.inverse == id)
        #expect(id.isWellFormed)
        #expect(id.inverse.isWellFormed)
    }

    @Test("TaskChanges from two tasks contains only changed fields")
    func taskChangesDiff() {
        var edited = sampleTask
        edited.title = "Buy oat milk"
        edited.due = nil
        edited.labelIDs = ["label-errands", "label-shop"]
        let changes = TaskChanges(from: sampleTask, to: edited)
        #expect(changes.title == FieldChange(old: "Buy milk", new: "Buy oat milk"))
        #expect(changes.due == FieldChange(old: sampleTask.due, new: nil))
        #expect(changes.labelIDs == FieldChange(old: ["label-errands"], new: ["label-errands", "label-shop"]))
        #expect(changes.notes == nil)
        #expect(changes.priority == nil)
        #expect(changes.position == nil)
        #expect(!changes.isEmpty)
        #expect(TaskChanges(from: sampleTask, to: sampleTask).isEmpty)

        var applied = sampleTask
        changes.apply(to: &applied)
        #expect(applied == edited)
        changes.inverse.apply(to: &applied)
        #expect(applied == sampleTask)
    }

    @Test("Commands survive a Codable round trip", arguments: Command.Kind.allCases)
    func codableRoundTrip(kind: Command.Kind) throws {
        let command = command(of: kind)
        let data = try JSONEncoder().encode(command)
        #expect(try JSONDecoder().decode(Command.self, from: data) == command)
    }
}
