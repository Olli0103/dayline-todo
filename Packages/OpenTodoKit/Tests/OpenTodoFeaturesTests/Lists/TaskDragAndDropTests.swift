import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar

/// Project "p" ("Home") with the section "s" ("Kitchen"): "a", "b", "c" under No section,
/// "k1" and "k2" in Kitchen with "sub" a subtask of "k1"; project "q" ("Work") with "w";
/// "i1", "i2" in the Inbox; "done" completed in No section.
private func dataset() -> (projects: [Project], sections: [ProjectSection], tasks: [TaskItem]) {
    func task(
        _ id: TaskID, project: ProjectID? = nil, section: SectionID? = nil, parent: TaskID? = nil, at position: Double
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, projectID: project, sectionID: section, parentID: parent, createdAt: now,
            position: position)
    }
    var done = task("done", project: "p", at: 500)
    done.completedAt = now
    return (
        [Project(id: "p", name: "Home", position: 1), Project(id: "q", name: "Work", position: 2)],
        [ProjectSection(id: "s", name: "Kitchen", projectID: "p", position: 1)],
        [
            task("a", project: "p", at: 1_000), task("b", project: "p", at: 2_000), task("c", project: "p", at: 3_000),
            task("k1", project: "p", section: "s", at: 1_000),
            task("k2", project: "p", section: "s", at: 2_000),
            task("sub", project: "p", section: "s", parent: "k1", at: 500),
            task("w", project: "q", at: 1_000),
            task("i1", at: 1_000), task("i2", at: 2_000), done,
        ]
    )
}

/// Drag and drop of tasks and VoiceOver's Move Up, Move Down and Move to… (issue #336): what
/// each drop writes, and that each is one undo step.
@Suite("Task drag and drop")
@MainActor
struct TaskDragAndDropTests {
    private let repository: FixtureRepository = {
        let data = dataset()
        return FixtureRepository(
            projects: data.projects, tasks: data.tasks, sections: data.sections, calendar: calendar, now: { now })
    }()

    private func lists() async -> (TaskLists, Task<Void, Never>) {
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let run = Task { await lists.run() }
        #expect(await eventually { lists.projects.hasLoaded })
        return (lists, run)
    }

    private func tasks(_ ids: [TaskID]) async -> [TaskItem] {
        var result: [TaskItem] = []
        for id in ids { if let task = await repository.task(id) { result.append(task) } }
        return result
    }

    /// The IDs of `ids` in `(position, id)` order.
    private func order(_ ids: [TaskID]) async -> [TaskID] {
        await tasks(ids).sorted { ($0.position, $0.id.rawValue) < ($1.position, $1.id.rawValue) }.map(\.id)
    }

    @Test("A drop among the rows of the same heading changes the order; undo restores it")
    func reorderInHeading() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = await tasks(["a", "b", "c"])
        let c = try #require(await repository.task("c"))
        // The list reports index 0: before "a".
        #expect(await lists.drop(c, at: 0, in: rows, heading: .section("p", nil)))
        #expect(await order(["a", "b", "c"]) == ["c", "a", "b"])
        #expect(await repository.task("c")?.position == 0)
        let toast = try #require(lists.undo.toast)
        #expect(toast.action == .reordered)
        await lists.undo.undo()
        #expect(await order(["a", "b", "c"]) == ["a", "b", "c"])
        #expect(await repository.task("c")?.position == 3_000)
    }

    @Test("Dragging down counts the dragged row once")
    func reorderDown() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = await tasks(["a", "b", "c"])
        let a = try #require(await repository.task("a"))
        // Dropped between "b" and "c": the list, still holding "a", reports index 2.
        #expect(await lists.drop(a, at: 2, in: rows, heading: .section("p", nil)))
        #expect(await order(["a", "b", "c"]) == ["b", "a", "c"])
        #expect(await repository.task("a")?.position == 2_500)
    }

    @Test("Move Up and Move Down: one step, offered only where it moves")
    func upAndDown() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        var rows = await tasks(["a", "b", "c"])
        let a = try #require(rows.first)
        #expect(!lists.canReorder(a, in: rows, .up))
        #expect(lists.canReorder(a, in: rows, .down))
        #expect(await lists.reorder(a, in: rows, .down))
        #expect(await order(["a", "b", "c"]) == ["b", "a", "c"])
        rows = await tasks(["b", "a", "c"])
        let c = try #require(await repository.task("c"))
        #expect(!lists.canReorder(c, in: rows, .down))
        #expect(await lists.reorder(c, in: rows, .up))
        #expect(await order(["a", "b", "c"]) == ["b", "c", "a"])
        #expect(lists.undo.toast?.action == .reordered)
    }

    @Test("A completed task is neither dragged nor moved")
    func completed() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let done = try #require(await repository.task("done"))
        #expect(!lists.canMove(done))
        #expect(!(await lists.drop(done, onProject: "q")))
        #expect(!(await lists.drop(done, at: 0, in: await tasks(["a", "b"]), heading: .section("p", nil))))
        #expect(await repository.task("done")?.projectID == "p")
    }

    @Test("A drop into another heading writes section, parent and position in one step")
    func intoSection() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let kitchen = await tasks(["k1", "sub", "k2"]).sorted { $0.position < $1.position }
        let b = try #require(await repository.task("b"))
        // Between "k1" and "k2" as shown (sub, k1, k2): index 2.
        #expect(await lists.drop(b, at: 2, in: kitchen, heading: .section("p", "s")))
        let moved = try #require(await repository.task("b"))
        #expect(moved.sectionID == "s")
        #expect(moved.parentID == nil)
        #expect(moved.position == 1_500)
        let toast = try #require(lists.undo.toast)
        #expect(toast.action == .moved(projectName: "Home › Kitchen"))
        await lists.undo.undo()
        let back = try #require(await repository.task("b"))
        #expect(back.sectionID == nil)
        #expect(back.position == 2_000)
    }

    @Test("A subtask dropped on a header leaves its parent and goes last in that heading")
    func subtaskOnHeader() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let sub = try #require(await repository.task("sub"))
        #expect(await lists.drop(sub, onHeading: .section("p", nil), list: await tasks(["a", "b", "c"])))
        let moved = try #require(await repository.task("sub"))
        #expect(moved.sectionID == nil)
        #expect(moved.parentID == nil)
        #expect(moved.position == 4_000)
        #expect(lists.undo.toast?.action == .moved(projectName: "Home"))
        await lists.undo.undo()
        #expect(await repository.task("sub")?.parentID == "k1")
        #expect(await repository.task("sub")?.sectionID == "s")
    }

    @Test("A drop on an empty heading takes the creation-time position")
    func emptyHeading() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let a = try #require(await repository.task("a"))
        #expect(await lists.drop(a, onHeading: .section("p", "s"), list: []))
        #expect(await repository.task("a")?.position == (now.timeIntervalSince1970 * 1_000).rounded())
    }

    @Test("A drop on a project or the Inbox in the sidebar moves the task with its subtree")
    func onProject() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let k1 = try #require(await repository.task("k1"))
        #expect(await lists.drop(k1, onProject: "q"))
        #expect(await repository.task("k1")?.projectID == "q")
        #expect(await repository.task("sub")?.projectID == "q")
        #expect(await repository.task("k1")?.position == 1_000, "A project change keeps the position")
        #expect(lists.undo.toast?.action == .moved(projectName: "Work"))
        await lists.undo.undo()
        #expect(await repository.taskSnapshot("k1")?.projectID == "p")
        #expect(await repository.task("sub")?.projectID == "p")

        // The same project: nothing to write.
        let a = try #require(await repository.task("a"))
        let toast = lists.undo.toast
        #expect(await lists.drop(a, onProject: "p"))
        #expect(lists.undo.toast == toast)

        // The Inbox.
        #expect(await lists.drop(a, onProject: nil))
        #expect(await repository.task("a")?.projectID == nil)
    }

    @Test("The Inbox: reordered in place; a task of a project dropped there leaves it")
    func inbox() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = await tasks(["i1", "i2"])
        let i2 = try #require(await repository.task("i2"))
        #expect(await lists.drop(i2, at: 0, in: rows, heading: .inbox))
        #expect(await order(["i1", "i2"]) == ["i2", "i1"])
        let w = try #require(await repository.task("w"))
        #expect(await lists.drop(w, at: 0, in: await tasks(["i2", "i1"]), heading: .inbox))
        #expect(await repository.task("w")?.projectID == nil)
    }

    @Test("A drop from another project onto a heading moves it to that project")
    func fromAnotherProject() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let w = try #require(await repository.task("w"))
        #expect(await lists.drop(w, at: 0, in: await tasks(["a", "b", "c"]), heading: .section("p", nil)))
        #expect(await repository.task("w")?.projectID == "p")
        #expect(lists.undo.toast?.action == .moved(projectName: "Home"))
    }

    @Test("A drop on a day in Upcoming keeps the time of day; undo restores the date")
    func onDay() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let day = CalendarDay(year: 2026, month: 3, day: 14)
        let plain = try #require(await repository.task("a"))
        let original = Due.floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30)
        var edited = plain
        edited.due = original
        _ = try await repository.perform(try #require(Command.update(plain, to: edited)))
        let timed = try #require(await repository.task("a"))
        #expect(await lists.drop(timed, onDay: day))
        #expect(await repository.task("a")?.due == .floating(day, hour: 9, minute: 30))
        #expect(lists.undo.toast?.action == .scheduled(.date(day)))
        await lists.undo.undo()
        #expect(await repository.task("a")?.due == original)

        // Without a date: the day, all day.
        let b = try #require(await repository.task("b"))
        #expect(await lists.drop(b, onDay: day))
        #expect(await repository.task("b")?.due == .allDay(day))
    }

    @Test("A task with its own time zone lands on the day it was moved to, as the viewer sees it")
    func zonedOnDay() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let calendar = Fixtures.referenceCalendar
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let day = CalendarDay(year: 2026, month: 3, day: 14)
        let plain = try #require(await repository.task("a"))
        // 06:00 on the 13th in Tokyo is 22:00 on the 12th in Berlin.
        var edited = plain
        edited.due = .zoned(CalendarDay(year: 2026, month: 3, day: 13), hour: 6, timeZone: tokyo)
        _ = try await repository.perform(try #require(Command.update(plain, to: edited)))
        let expected = Due.zoned(day.adding(days: 1), hour: 6, timeZone: tokyo)

        // A drop on a day of Upcoming.
        let stored = try #require(await repository.task("a"))
        #expect(await lists.drop(stored, onDay: day))
        #expect(await repository.task("a")?.due == expected)
        #expect(await repository.task("a")?.due?.local(in: calendar).date == day)
        await lists.undo.undo()

        // A drop at a place in another day.
        #expect(await lists.dropInUpcoming(stored, at: 0, in: [], day: day))
        #expect(await repository.task("a")?.due == expected)
        await lists.undo.undo()

        // A multi-row drag uses the same viewer calendar on both drop targets.
        let other = try #require(await repository.task("b"))
        #expect(await lists.drop([stored, other], onDay: day))
        #expect(await repository.task("a")?.due == expected)
        #expect(await repository.task("b")?.due == .allDay(day))
        await lists.undo.undo()
        #expect(await repository.task("a")?.due == stored.due)
        #expect(await lists.dropInUpcoming([stored, other], at: 0, in: [], day: day))
        #expect(await repository.task("a")?.due == expected)
        #expect(await repository.task("b")?.due == .allDay(day))
        await lists.undo.undo()

        // Schedule in a menu. Tomorrow is the 12th, where Berlin already sees the task.
        #expect(await lists.schedule(stored, .tomorrow, calendar: calendar))
        #expect(await repository.task("a")?.due == stored.due)
        #expect(await lists.schedule(stored, on: day, calendar: calendar))
        #expect(await repository.task("a")?.due == expected)
    }

    @Test("A viewer's tasks are not moved, and a project the user may only view takes no drops")
    func viewer() async throws {
        await repository.setTeam(Team(me: nil, memberships: [ProjectMembership(projectID: "q", role: .viewer)]))
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await eventually { lists.team.isReadOnly("q") })
        let w = try #require(await repository.task("w"))
        #expect(!lists.canMove(w))
        #expect(!lists.canReorder(w, in: [w], .down))
        #expect(!(await lists.drop(w, onProject: "p")))
        #expect(!(await lists.drop(w, onDay: CalendarDay(year: 2026, month: 3, day: 14))))
        #expect(await repository.task("w")?.projectID == "q")
        #expect(await repository.task("w")?.due == nil)

        let a = try #require(await repository.task("a"))
        #expect(lists.canMove(a))
        #expect(!lists.acceptsDrop(in: "q"))
        #expect(lists.acceptsDrop(in: "p") && lists.acceptsDrop(in: nil))
        #expect(!(await lists.drop(a, onProject: "q")))
        #expect(!(await lists.drop(a, at: 0, in: [w], heading: .section("q", nil))))
        #expect(!(await lists.drop(a, at: 0, inProjectRows: [w], of: "q")))
        #expect(await repository.task("a")?.projectID == "p")
        #expect(lists.undo.toast == nil)
    }

    @Test("A drop into a shared project copies the task there, one undo step; no role is read-only (issue #334)")
    func sharedProject() async throws {
        await repository.setTeam(
            Team(
                me: "u-me",
                memberships: [
                    ProjectMembership(projectID: "q", role: .editor, members: [ProjectMember(id: "u-me", name: "Me")])
                ]))
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await eventually { lists.team.isShared("q") })
        let k1 = try #require(await repository.task("k1"))
        #expect(lists.acceptsDrop(in: "q"))
        #expect(await lists.drop(k1, onProject: "q"))
        // Into another sharing scope: a copy with its subtask, the originals in the trash.
        let copies = await repository.projectSnapshot("q").filter { $0.title == "k1" || $0.title == "sub" }
        #expect(copies.count == 2)
        #expect(!copies.contains { $0.id == "k1" || $0.id == "sub" })
        #expect(await repository.task("k1")?.isDeleted == true)
        await lists.undo.undo()
        #expect(await repository.taskSnapshot("k1")?.projectID == "p")
        #expect(await repository.projectSnapshot("q").allSatisfy { $0.title != "k1" })

        // A shared project whose membership has no role takes no drops, and its tasks stay.
        await repository.setTeam(Team(me: "u-me", memberships: [ProjectMembership(projectID: "q", role: nil)]))
        #expect(await eventually { !lists.acceptsDrop(in: "q") })
        let w = try #require(await repository.task("w"))
        #expect(!lists.canMove(w))
    }

    @Test("A list of the whole project without headers reorders within the task's heading")
    func projectRows() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        // As the Mac shows the project: every open task by (position, id), sections mixed.
        let rows = await tasks(["sub", "a", "k1", "b", "k2", "c"]).sorted {
            ($0.position, $0.id.rawValue) < ($1.position, $1.id.rawValue)
        }
        #expect(rows.map(\.id) == ["sub", "a", "k1", "b", "k2", "c"])
        #expect(TaskLists.headingRows(of: rows[1], in: rows).map(\.id) == ["a", "b", "c"])
        // "c" dropped right below "a" (index 2, before "k1"): before "b", the next row of
        // its heading.
        let c = try #require(await repository.task("c"))
        #expect(await lists.drop(c, at: 2, inProjectRows: rows, of: "p"))
        #expect(await order(["a", "b", "c"]) == ["a", "c", "b"])
        #expect(await repository.task("c")?.sectionID == nil, "It stays in its heading")
        #expect(lists.undo.toast?.action == .reordered)

        // Dropped at the very end: after the last row of its heading.
        let moved = await tasks(["sub", "a", "k1", "c", "b", "k2"]).sorted {
            ($0.position, $0.id.rawValue) < ($1.position, $1.id.rawValue)
        }
        let a = try #require(await repository.task("a"))
        #expect(await lists.drop(a, at: moved.count, inProjectRows: moved, of: "p"))
        #expect(await order(["a", "b", "c"]) == ["c", "b", "a"])

        // A task of another project moves to this one.
        let w = try #require(await repository.task("w"))
        #expect(await lists.drop(w, at: 0, inProjectRows: rows, of: "p"))
        #expect(await repository.task("w")?.projectID == "p")
    }

    @Test("Move to… offers the other headings and the other days")
    func moveChoices() async throws {
        let k1 = try #require(await repository.task("k1"))
        let items = [
            ProjectSectionItem(section: nil, tasks: await tasks(["a", "b"]), showsHeading: true),
            ProjectSectionItem(
                section: ProjectSection(id: "s", name: "Kitchen", projectID: "p"), tasks: [k1], showsHeading: true),
        ]
        #expect(TaskMoveChoices.headings(for: k1, in: items).map(\.id) == [ProjectSectionItem.noSectionID])
        let days = (10...16).map { CalendarDay(year: 2026, month: 3, day: $0) }
        let choices = TaskMoveChoices.days(days, except: CalendarDay(year: 2026, month: 3, day: 12))
        #expect(choices.count == 6)
        #expect(!choices.contains(CalendarDay(year: 2026, month: 3, day: 12)))
    }
}

/// The ordering catalog (App/Shared/Ordering/Ordering.xcstrings, issue #336) holds English
/// and German text for exactly the keys of ``OrderingStrings/localizationKeys``.
@Suite("Ordering strings")
struct OrderingStringsTests {
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Lists/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/Ordering/Ordering.xcstrings")
        guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { localization in
                (localization["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }()

    @Test("Every string has English and German text, with the key's placeholders")
    func translated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/Ordering/Ordering.xcstrings is readable")
        for (key, values) in catalog {
            #expect(values["en"] == key, "\(key) has its English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            #expect(
                values["de"]?.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count,
                "\(key) keeps its placeholders in German")
        }
    }

    @Test("The catalog holds exactly the keys the app uses")
    func sameKeys() throws {
        let catalog = try #require(Self.catalog)
        let keys = Set(OrderingStrings.localizationKeys)
        #expect(keys.count == OrderingStrings.localizationKeys.count, "No key is listed twice")
        #expect(Set(catalog.keys) == keys)
    }
}
