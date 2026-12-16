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

    @Test(
        "An explicit choice wins: with the time also at midnight, without it all-day (issue #43)",
        arguments: ["Europe/Berlin", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Kiritimati"])
    func explicitTime(_ identifier: String) throws {
        let zone = try Self.zone(identifier)
        let day = CalendarDay(year: 2026, month: 12, day: 24)
        let midnight = try Self.moment(day, "00:00", zone)
        let afternoon = try Self.moment(day, "14:45", zone)
        #expect(ShortcutDue.due(for: midnight, includesTime: true, in: zone) == .floating(day, hour: 0))
        #expect(ShortcutDue.due(for: afternoon, includesTime: true, in: zone) == .floating(day, hour: 14, minute: 45))
        #expect(ShortcutDue.due(for: afternoon, includesTime: false, in: zone) == .allDay(day))
        #expect(ShortcutDue.due(for: midnight, includesTime: false, in: zone) == .allDay(day))
        // Shortcuts made before the choice existed read the time as they did.
        #expect(ShortcutDue.due(for: midnight, includesTime: nil, in: zone) == .allDay(day))
        #expect(ShortcutDue.due(for: afternoon, includesTime: nil, in: zone) == .floating(day, hour: 14, minute: 45))
    }

    @Test("Across a clock change the explicit time is the one the clock shows")
    func explicitTimeAcrossClockChange() throws {
        // Chile's clocks go from 24:00 to 01:00 on 6 September 2026: the day starts at 01:00.
        let santiago = try Self.zone("America/Santiago")
        let spring = CalendarDay(year: 2026, month: 9, day: 6)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = santiago
        let start = calendar.startOfDay(for: try Self.moment(spring, "12:00", santiago))
        #expect(ShortcutDue.due(for: start, includesTime: true, in: santiago) == .floating(spring, hour: 1))
        #expect(ShortcutDue.due(for: start, includesTime: nil, in: santiago) == .allDay(spring))
        // Berlin's clocks go back at 03:00 on 25 October 2026; 02:30 happens twice.
        let berlin = try Self.zone("Europe/Berlin")
        let autumn = CalendarDay(year: 2026, month: 10, day: 25)
        let twoThirty = try Self.moment(autumn, "02:30", berlin)
        #expect(ShortcutDue.due(for: twoThirty, in: berlin) == .floating(autumn, hour: 2, minute: 30))
        #expect(
            ShortcutDue.due(for: twoThirty.addingTimeInterval(3_600), in: berlin)
                == .floating(autumn, hour: 2, minute: 30))
    }

    @Test("The answer says the resolved day, and the time only when there is one")
    func answerText() throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = try Self.zone("Europe/Berlin")
        let german = Locale(identifier: "de_DE")
        let day = CalendarDay(year: 2026, month: 12, day: 18)

        let timed = try #require(ShortcutDue.text(for: .floating(day, hour: 9), calendar: berlin, locale: german))
        #expect(timed.contains("18") && timed.range(of: #"\b0?9:00\b"#, options: .regularExpression) != nil, "\(timed)")
        let allDay = try #require(ShortcutDue.text(for: .allDay(day), calendar: berlin, locale: german))
        #expect(allDay.contains("18") && !allDay.contains(":"), "\(allDay)")
        let midnight = try #require(ShortcutDue.text(for: .floating(day, hour: 0), calendar: berlin, locale: german))
        #expect(midnight.range(of: #"\b0?0:00\b"#, options: .regularExpression) != nil, "\(midnight)")
        // A due in another zone is said on this device's clock: 09:00 in New York is 15:00 here.
        let zoned = Due.zoned(day, hour: 9, timeZone: try Self.zone("America/New_York"))
        let converted = try #require(ShortcutDue.text(for: zoned, calendar: berlin, locale: german))
        #expect(converted.contains("15:00"), "\(converted)")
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
