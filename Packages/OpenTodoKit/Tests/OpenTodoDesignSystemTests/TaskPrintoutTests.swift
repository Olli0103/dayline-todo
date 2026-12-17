import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// What the Mac prints for a list (File › Print) and what it offers the Services menu for the
/// selected tasks (audit F-20). Against the fixed reference date: Wednesday 11 March 2026,
/// 11:00 in Berlin.
@Suite("TaskPrintout")
struct TaskPrintoutTests {
    static let now = Fixtures.referenceDate
    static let berlin = Fixtures.referenceCalendar
    static let today = CalendarDay(now, in: berlin)
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")
    static let secret = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"
    static let groceries = ProjectID("groceries")
    static let work = ProjectID("work")

    static func task(
        _ title: String, notes: String? = nil, due: Due? = nil, project: ProjectID? = nil, completed: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: .generate(), title: title, notes: notes, due: due,
            completedAt: completed ? Fixtures.referenceDate : nil, projectID: project,
            createdAt: Fixtures.referenceDate)
    }

    static func context(_ locale: Locale = english, omitting project: ProjectID? = nil) -> TaskPrintout.Context {
        TaskPrintout.Context(
            now: now, calendar: berlin, locale: locale,
            projectNames: [groceries: "Groceries", work: "Work"], omittingProject: project)
    }

    // MARK: - Rows

    @Test("A row has the title, then the due date and the project")
    func rowDetails() {
        let rows = TaskPrintout.rows(
            [.init(Self.task("Buy milk", due: .allDay(Self.today.adding(days: 1)), project: Self.groceries))],
            context: Self.context())
        #expect(rows == [TaskPrintout.Row(title: "Buy milk", details: ["Tomorrow", "Groceries"], depth: 0)])

        let german = TaskPrintout.rows(
            [.init(Self.task("Milch kaufen", due: .floating(Self.today, hour: 18), project: Self.groceries))],
            context: Self.context(Self.german))
        #expect(german.first?.details == ["Heute, 18:00", "Groceries"])
    }

    @Test("A task without a date or project has no details; an unknown project is left out")
    func noDetails() {
        let rows = TaskPrintout.rows(
            [.init(Self.task("Call Anna")), .init(Self.task("Gone", project: ProjectID("deleted")))],
            context: Self.context())
        #expect(rows.map(\.details) == [[], []])
    }

    @Test("A project's own printout doesn't repeat its name on every row")
    func omitsListProject() {
        let rows = TaskPrintout.rows(
            [
                .init(Self.task("Buy milk", project: Self.groceries)),
                .init(Self.task("Report", project: Self.work)),
            ],
            context: Self.context(omitting: Self.groceries))
        #expect(rows.map(\.details) == [[], ["Work"]])
    }

    @Test("Subtasks keep their depth and leave out the project, which is their parent's")
    func subtasks() {
        let rows = TaskPrintout.rows(
            [
                .init(Self.task("Plan trip", project: Self.work)),
                .init(Self.task("Book train", due: .allDay(Self.today), project: Self.work), depth: 1),
                .init(Self.task("Seat", project: Self.work), depth: 2),
            ],
            context: Self.context())
        #expect(rows.map(\.depth) == [0, 1, 2])
        #expect(rows.map(\.details) == [["Work"], ["Today"], []])
    }

    @Test("A completed task is marked and its past date is never called overdue")
    func completed() {
        let rows = TaskPrintout.rows(
            [.init(Self.task("Paid rent", due: .allDay(Self.today.adding(days: -1)), completed: true))],
            context: Self.context())
        #expect(rows.first?.isCompleted == true)
        #expect(rows.first?.details == ["Yesterday"])
    }

    @Test("An encrypted title prints as the placeholder, in English and German")
    func encryptedTitle() {
        let english = TaskPrintout.rows([.init(Self.task(Self.secret))], context: Self.context())
        #expect(english.first?.title == "Encrypted title")
        #expect(english.first?.isTitleEncrypted == true)
        let german = TaskPrintout.rows([.init(Self.task(Self.secret))], context: Self.context(Self.german))
        #expect(german.first?.title == "Verschlüsselter Titel")
    }

    // MARK: - Sections

    @Test("Sections without rows are left out; the printout says when nothing is left")
    func emptySections() {
        let row = TaskPrintout.Row(title: "Buy milk", details: [], depth: 0)
        let printout = TaskPrintout(
            title: "Upcoming", subtitle: nil,
            sections: [
                .init(heading: "Thursday", rows: []),
                .init(heading: "Friday", rows: [row]),
            ])
        #expect(printout.sections == [.init(heading: "Friday", rows: [row])])
        #expect(!printout.isEmpty)
        #expect(TaskPrintout(title: "Inbox", subtitle: nil, sections: [.init(heading: nil, rows: [])]).isEmpty)
    }

    // MARK: - Services

    @Test("One task without notes is just its title, so Look Up and Search work on it")
    func servicesTitleOnly() {
        #expect(TaskPrintout.servicesText([Self.task("Buy milk")], locale: Self.english) == "Buy milk")
        #expect(TaskPrintout.servicesText([], locale: Self.english) == "")
    }

    @Test("Notes follow their title, indented, without blank lines around them")
    func servicesNotes() {
        let tasks = [
            Self.task("Buy milk", notes: "\n2 litres\n\noat milk\n  "),
            Self.task("Call Anna"),
        ]
        #expect(
            TaskPrintout.servicesText(tasks, locale: Self.english)
                == "Buy milk\n  2 litres\n\n  oat milk\nCall Anna")
    }

    @Test("An encrypted title is the placeholder; encrypted notes are left out")
    func servicesEncrypted() {
        let tasks = [
            Self.task(Self.secret, notes: "Kept"),
            Self.task("Call Anna", notes: Self.secret),
        ]
        #expect(
            TaskPrintout.servicesText(tasks, locale: Self.german)
                == "Verschlüsselter Titel\n  Kept\nCall Anna")
    }
}
