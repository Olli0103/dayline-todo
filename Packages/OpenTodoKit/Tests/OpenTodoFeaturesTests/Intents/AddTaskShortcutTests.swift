import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

@Suite("Add Task from Siri and Shortcuts (P1-6)")
struct AddTaskShortcutTests {
    private static func zone(_ identifier: String) throws -> TimeZone {
        try #require(TimeZone(identifier: identifier))
    }

    /// The moment `time` on `day` in `zone`.
    private static func moment(_ day: CalendarDay, _ time: String, _ zone: TimeZone) throws -> Date {
        try #require(Due(date: day, time: WallTime(time), timeZoneIdentifier: zone.identifier).zonedInstant)
    }

    @Test("A due date with a time keeps the time, as the user reads it, floating")
    func keepsTime() throws {
        let day = CalendarDay(year: 2026, month: 12, day: 24)
        for identifier in ["Europe/Berlin", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Kiritimati"] {
            let zone = try Self.zone(identifier)
            for time in ["00:01", "09:30", "23:59"] {
                let due = ShortcutDue.due(for: try Self.moment(day, time, zone), in: zone)
                #expect(due == Due(date: day, time: WallTime(time)), "\(time) in \(identifier)")
                #expect(!due.isZoned)
            }
        }
    }

    @Test("A date alone, the start of its day, is all-day; also where that day has no midnight")
    func dateOnly() throws {
        let berlin = try Self.zone("Europe/Berlin")
        let day = CalendarDay(year: 2026, month: 12, day: 24)
        #expect(ShortcutDue.due(for: try Self.moment(day, "00:00", berlin), in: berlin) == .allDay(day))

        // Chile's clocks go from 24:00 to 01:00: the day starts at 01:00.
        let santiago = try Self.zone("America/Santiago")
        let spring = CalendarDay(year: 2026, month: 9, day: 6)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = santiago
        let noon = try Self.moment(spring, "12:00", santiago)
        let start = calendar.startOfDay(for: noon)
        #expect(calendar.component(.hour, from: start) == 1, "The day this test is about")
        #expect(ShortcutDue.due(for: start, in: santiago) == .allDay(spring))
        #expect(ShortcutDue.due(for: noon, in: santiago) == .floating(spring, hour: 12))
    }

    @Test("The time reaches the stored task, in the chosen workspace's Inbox, with no window open")
    func storedTask() async throws {
        let now = Fixtures.referenceDate
        let base = FixtureRepository(
            projects: [], tasks: [], calendar: Fixtures.referenceCalendar, now: { now },
            workspaces: [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true), Workspace(id: "ws-work", name: "Work"),
            ])
        let repository = WorkspaceScopedRepository(
            base: base,
            selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        let zone = try Self.zone("Europe/Berlin")
        let day = CalendarDay(year: 2026, month: 12, day: 24)
        let due = ShortcutDue.due(for: try Self.moment(day, "14:45", zone), in: zone)
        try await repository.create(TaskDraft(title: "Call the plumber", due: due), taskID: "new", at: now)
        let task = try #require(await base.taskSnapshot("new"))
        #expect(task.due == .floating(day, hour: 14, minute: 45))
        #expect(task.workspaceID == "ws-work")
    }

    @Test("A saved project or task is found in any workspace; only the chosen one's are suggested, archived ones never")
    func savedProjects() async throws {
        let now = Fixtures.referenceDate
        var old = Project(id: "old", name: "Old", position: 3, workspaceID: "ws-work")
        old.isArchived = true
        let base = FixtureRepository(
            projects: [
                Project(id: "garden", name: "Garden", position: 1),
                Project(id: "website", name: "Website", position: 2, workspaceID: "ws-work"), old,
            ],
            tasks: [
                TaskItem(id: "ship", title: "Ship it", projectID: "website", createdAt: now),
                TaskItem(id: "archived", title: "Old one", projectID: "old", createdAt: now),
            ],
            calendar: Fixtures.referenceCalendar, now: { now },
            workspaces: [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true), Workspace(id: "ws-work", name: "Work"),
            ])
        let repository = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))

        #expect(await ProjectShortcutQuery.suggestedProjects(in: repository).map(\.id) == ["garden"])
        let saved = await ProjectShortcutQuery.projects(for: ["website", "old", "unknown"], in: repository)
        #expect(saved.map(\.id) == ["website"])
        let tasks = await TaskShortcutQuery.tasks(for: ["ship", "archived"], in: repository)
        #expect(tasks.map(\.id) == ["ship"])
        #expect(tasks.first?.projectName == "Website")
    }
}
