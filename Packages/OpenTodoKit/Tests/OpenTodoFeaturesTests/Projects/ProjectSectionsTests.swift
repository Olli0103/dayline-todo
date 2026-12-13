import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import Testing

@Suite("Project screen: section headings, counts, sort")
struct ProjectSectionsTests {
    static let calendar = Fixtures.referenceCalendar
    static let data = Fixtures.sample(.english)
    static let today = CalendarDay(Fixtures.referenceDate, in: calendar)

    static func groups(_ project: P) -> [SectionGroup] {
        let tasks = data.tasks.filter { !$0.isCompleted && $0.projectID == project.en }.sortedForList()
        return SectionGrouping.groups(of: project.en, tasks: tasks, sections: data.sections)
    }

    @Test("Work: No section first, then Meetings and the empty Planning, each with its count")
    func work() {
        let items = ProjectSectionLayout.items(Self.groups(.work))
        #expect(items.map(\.section?.name) == [nil, "Meetings", "Planning"])
        #expect(items.map(\.id) == [
            ProjectSectionItem.noSectionID,
            Fixtures.SampleSection.meetings.id(.english).rawValue,
            Fixtures.SampleSection.planning.id(.english).rawValue,
        ])
        #expect(items.map(\.count) == [7, 3, 0])
        #expect(items.allSatisfy { $0.showsHeading }, "No section has a heading next to other sections")
        #expect(items[1].tasks.map(\.id) == [T.standUpNotes, .tokyoCall, .newYorkReview].map(\.en))
    }

    @Test("A project without sections shows its tasks without any heading")
    func noSections() {
        let tasks = Self.data.tasks.filter { !$0.isCompleted && $0.projectID == P.work.en }
        let groups = SectionGrouping.groups(of: P.work.en, tasks: tasks, sections: [])
        let items = ProjectSectionLayout.items(groups)
        #expect(items.count == 1)
        #expect(items[0].section == nil)
        #expect(!items[0].showsHeading)
        #expect(items[0].count == 10)
    }

    @Test("Manual keeps list order")
    func manual() {
        let tasks = Self.groups(.work)[0].tasks
        #expect(ProjectTaskSort.manual.sorted(tasks, calendar: Self.calendar) == tasks)
    }

    @Test("Date: earliest due first, all-day before timed on a day, undated last, ties in list order")
    func byDate() {
        let day = Self.today
        func task(_ id: String, _ due: Due?, position: Double) -> TaskItem {
            TaskItem(
                id: TaskID(id), title: id, due: due, projectID: "p", createdAt: Fixtures.referenceDate,
                position: position)
        }
        let tasks = [
            task("undated-1", nil, position: 1),
            task("tomorrow-9", .floating(day.adding(days: 1), hour: 9), position: 2),
            task("today-18", .floating(day, hour: 18), position: 3),
            task("today-all-day", .allDay(day), position: 4),
            task("undated-2", nil, position: 5),
            task("yesterday", .allDay(day.adding(days: -1)), position: 6),
            task("today-all-day-2", .allDay(day), position: 7),
            task("today-0", .floating(day, hour: 0), position: 8),
        ]
        let sorted = ProjectTaskSort.date.sorted(tasks, calendar: Self.calendar).map(\.id.rawValue)
        #expect(sorted == [
            "yesterday", "today-all-day", "today-all-day-2", "today-0", "today-18", "tomorrow-9",
            "undated-1", "undated-2",
        ])
    }

    @Test("Priority: 1 first, ties in list order")
    func byPriority() {
        let tasks = Self.groups(.work)[0].tasks
        let sorted = ProjectTaskSort.priority.sorted(tasks, calendar: Self.calendar)
        #expect(sorted.map(\.priority) == sorted.map(\.priority).sorted())
        #expect(Set(sorted.map(\.id)) == Set(tasks.map(\.id)))
        for priority in 1...4 {
            let inList = tasks.filter { $0.priority == priority }.map(\.id)
            #expect(sorted.filter { $0.priority == priority }.map(\.id) == inList)
        }
        #expect(sorted.first?.id == T.expenseReport.en)
    }

    @Test("Sorting applies inside each heading, never across headings")
    func sortInsideHeadings() {
        let groups = Self.groups(.work)
        for sort in ProjectTaskSort.allCases {
            let items = ProjectSectionLayout.items(groups, sort: sort, calendar: Self.calendar)
            #expect(items.map(\.id) == ProjectSectionLayout.items(groups).map(\.id))
            for (item, group) in zip(items, groups) {
                #expect(Set(item.tasks.map(\.id)) == Set(group.tasks.map(\.id)))
            }
        }
    }
}
