#if os(iOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Keep Server's Version… and Compare Versions… are sheets of the open task
/// (``TaskDetailContinuity``), as its When and Deadline sheets are: presented above the
/// layout switch, they stay open while a window crosses the size-class boundary, and they
/// close once what they show is settled. Closing the refused change keeps the user's values.
/// Invented data only.
@MainActor
struct TaskDetailContinuitySheetTests {
    private static let now = Date(timeIntervalSince1970: 1_772_000_000)

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private func makeRepository() -> FixtureRepository {
        let now = Self.now
        return FixtureRepository(
            tasks: [TaskItem(id: "task", title: "Plan the garden", createdAt: now)], calendar: Self.calendar,
            now: { now })
    }

    /// The open detail of the one task of `repository`, in `continuity`.
    private func open(
        _ repository: FixtureRepository, in continuity: TaskDetailContinuity
    ) async throws -> (TaskDetailModel, Task<Void, Never>) {
        let detail = TaskLists(repository: repository).detailModel("task")
        let run = Task { await detail.run() }
        try await waitFor { detail.phase == .loaded }
        continuity.opened("task", model: detail)
        return (detail, run)
    }

    /// The server refused a new title for the task: the detail says "Change refused".
    private func refuseRename(in repository: FixtureRepository) async throws {
        let task = try #require(await repository.allTasks().first)
        var renamed = task
        renamed.title = "Plan the herb garden"
        await repository.setFailure(.rejecting(reason: "forbidden"))
        _ = try await repository.perform(try #require(Command.update(task, to: renamed)))
        await repository.setFailure(nil)
    }

    @Test("Keep Server's Version… stays open while the layout changes and closes once the server's version is kept")
    func refusedChangeStaysUntilKept() async throws {
        let repository = makeRepository()
        let continuity = TaskDetailContinuity()
        try await refuseRename(in: repository)
        let (detail, run) = try await open(repository, in: continuity)
        defer { run.cancel() }
        try await waitFor { detail.canKeepServerVersion }

        await detail.showRefusedChange(calendar: Self.calendar)
        continuity.present(.refusedChange)
        continuity.layoutWillChange()
        #expect(continuity.sheet == .refusedChange)
        #expect(!continuity.isSheetSettled)

        #expect(await detail.keepServerVersion())
        #expect(continuity.isSheetSettled, "Nothing is left to keep: the sheet closes")
    }

    @Test("Cancel on the refused change puts it away and keeps the user's values")
    func cancellingTheRefusedChange() async throws {
        let repository = makeRepository()
        let continuity = TaskDetailContinuity()
        try await refuseRename(in: repository)
        let (detail, run) = try await open(repository, in: continuity)
        defer { run.cancel() }
        try await waitFor { detail.canKeepServerVersion }

        await detail.showRefusedChange(calendar: Self.calendar)
        continuity.present(.refusedChange)
        continuity.present(nil)
        #expect(detail.refusedChange == nil, "A later refusal opens the sheet afresh")
        #expect(detail.canKeepServerVersion, "The user's values stay on the device")
    }

    @Test("Compare Versions… stays open while the layout changes and closes once a version is kept")
    func noteConflictStaysUntilChosen() async throws {
        let repository = makeRepository()
        let continuity = TaskDetailContinuity()
        let (detail, run) = try await open(repository, in: continuity)
        defer { run.cancel() }
        detail.notesDraft = "Water the plants"
        await detail.commitNotes()
        detail.notesDraft = "Water before breakfast"
        var changed = try #require(await repository.allTasks().first)
        changed.notes = "Water after sunset"
        await repository.receiveRevision(changed)
        try await waitFor { detail.noteConflict != nil }

        continuity.present(.noteConflict)
        continuity.layoutWillChange()
        #expect(continuity.sheet == .noteConflict)
        #expect(!continuity.isSheetSettled)

        let conflict = try #require(detail.noteConflict)
        await detail.resolveNoteConflict(conflict, keeping: .stored)
        #expect(continuity.isSheetSettled, "Nothing is left to choose: the sheet closes")
    }

    @Test("The other sheets close only when the user closes them")
    func otherSheetsAreNeverSettled() async throws {
        let continuity = TaskDetailContinuity()
        let (_, run) = try await open(makeRepository(), in: continuity)
        defer { run.cancel() }
        #expect(!continuity.isSheetSettled)
        for sheet in [TaskDetailSheet.when, .deadline, .customRepeat, .addToNote] {
            continuity.present(sheet)
            #expect(!continuity.isSheetSettled)
        }
    }
}
#endif
