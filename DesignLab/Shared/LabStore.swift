import Foundation
import Observation
import OpenTodoFixtures
import OpenTodoModel

/// A section of a project (server entity `section`, server-contract.md §3; the client
/// model gets it in WP-27).
struct LabSection: Identifiable, Hashable, Sendable {
    let id: SectionID
    let projectID: ProjectID
    let name: String
    let position: Double
}

/// A label (server entity `label`; client model in WP-27).
struct LabLabel: Identifiable, Hashable, Sendable {
    let id: LabelID
    let name: String
    /// The server's colour string, `#rrggbb` in the fixtures.
    let color: String?
}

/// Server task fields the client model does not have yet (server-contract.md §3:
/// `evening`, `deadline`). Kept beside the tasks for the prototype only, so the concept
/// can show them; the real app needs the model change proposed in docs/ux-concept.md.
struct LabExtras: Hashable, Sendable {
    var evening = false
    var deadline: CalendarDay?
}

/// A project in the flattened project tree, with its nesting depth.
struct ProjectEntry: Identifiable, Hashable {
    let project: Project
    let depth: Int
    var id: ProjectID { project.id }
}

/// Today's groups: Overdue, the day, This Evening.
struct LabToday {
    var overdue: [TaskItem]
    var day: [TaskItem]
    var evening: [TaskItem]

    var count: Int { overdue.count + day.count + evening.count }
    var isEmpty: Bool { count == 0 }
}

/// The prototype's data: the shared fixtures (OpenTodoFixtures) plus a few invented
/// tasks, sections and labels that the concept screens need. All in memory, all
/// invented, English and German. The clock is fixed (``now``) so screenshots are stable.
@MainActor
@Observable
final class LabStore {
    /// Wednesday 11 March 2026, 11:00 in Berlin (``Fixtures/referenceDate``).
    static let now = Fixtures.referenceDate
    static let calendar = Fixtures.referenceCalendar

    let language: FixtureLanguage
    var projects: [Project]
    var tasks: [TaskItem]
    var sections: [LabSection]
    var labels: [LabLabel]
    var extras: [TaskID: LabExtras]
    /// The last task completed, for the Undo shown in the bottom accessory.
    var lastCompleted: TaskItem?

    var today: CalendarDay { CalendarDay(Self.now, in: Self.calendar) }

    init(language: FixtureLanguage, empty: Bool = false) {
        self.language = language
        let base = Fixtures.sample(language, now: Self.now, calendar: Self.calendar)
        let extra = LabSample(language: language, today: CalendarDay(Self.now, in: Self.calendar))
        projects = base.projects + extra.projects
        tasks = empty ? [] : base.tasks + extra.tasks
        sections = extra.sections
        labels = extra.labels
        extras = empty ? [:] : extra.extras

        // The task the detail screen opens on gets notes, a label and a priority.
        let detailID = Self.detailTaskID(language)
        if let index = tasks.firstIndex(where: { $0.id == detailID }) {
            tasks[index].priority = 2
            tasks[index].notes = language == .german
                ? "Drei Zahlen, die sich bewegt haben, und warum. Höchstens zehn Folien."
                : "Three numbers that moved, and why. Ten slides at most."
            tasks[index].labelIDs = extra.labels.last.map { [$0.id] } ?? []
            extras[detailID] = LabExtras(deadline: today.adding(days: 3))
        }
    }

    /// The task the detail and When screens open on: "Prepare slides for the quarterly
    /// review" (Work, due tomorrow, with subtasks).
    nonisolated static func detailTaskID(_ language: FixtureLanguage) -> TaskID {
        Fixtures.SampleTask.prepareSlides.id(language)
    }

    // MARK: - Lookups

    func project(_ id: ProjectID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    func task(_ id: TaskID) -> TaskItem? {
        tasks.first { $0.id == id }
    }

    func section(_ id: SectionID?) -> LabSection? {
        guard let id else { return nil }
        return sections.first { $0.id == id }
    }

    func labels(for task: TaskItem) -> [LabLabel] {
        task.labelIDs.compactMap { id in labels.first { $0.id == id } }
    }

    func extra(for task: TaskItem) -> LabExtras {
        extras[task.id] ?? LabExtras()
    }

    /// Top-level projects in server order, each followed by its sub-projects.
    var projectTree: [ProjectEntry] {
        func children(of parent: ProjectID?, depth: Int) -> [ProjectEntry] {
            projects
                .filter { $0.parentID == parent }
                .sortedForList()
                .flatMap { [ProjectEntry(project: $0, depth: depth)] + children(of: $0.id, depth: depth + 1) }
        }
        return children(of: nil, depth: 0)
    }

    // MARK: - Lists

    private var openTasks: [TaskItem] {
        tasks.filter { !$0.isCompleted && !$0.isDeleted }
    }

    /// No project and no plan (server-contract.md §6 "Inbox"); subtasks travel with
    /// their parent.
    var inbox: [TaskItem] {
        openTasks.filter { $0.isInInbox && $0.parentID == nil }.sortedForList()
    }

    /// Overdue, today and This Evening. A deadline of today also brings a task in.
    var todayGroups: LabToday {
        let buckets = TodayBucketing.buckets(for: openTasks, now: Self.now, calendar: Self.calendar)
        let shown = Set((buckets.overdue + buckets.today).map(\.id))
        let deadlineToday = openTasks.filter { !shown.contains($0.id) && extra(for: $0).deadline == today }
        let day = buckets.today + deadlineToday
        return LabToday(
            overdue: buckets.overdue,
            day: day.filter { !extra(for: $0).evening },
            evening: day.filter { extra(for: $0).evening })
    }

    /// The next 14 days, every day, with the tasks due on it.
    var upcomingDays: [UpcomingDay] {
        let grouped = UpcomingGrouping.days(for: openTasks, now: Self.now, calendar: Self.calendar)
        return (1...14).map { offset in
            let day = today.adding(days: offset)
            return grouped.first { $0.day == day } ?? UpcomingDay(day: day, tasks: [])
        }
    }

    /// A project's open top-level tasks without a section, then each section's.
    func groups(in projectID: ProjectID) -> [(section: LabSection?, tasks: [TaskItem])] {
        let own = openTasks.filter { $0.projectID == projectID && $0.parentID == nil }.sortedForList()
        let projectSections = sections.filter { $0.projectID == projectID }.sorted { $0.position < $1.position }
        let loose = own.filter { $0.sectionID == nil || section($0.sectionID) == nil }
        var result: [(section: LabSection?, tasks: [TaskItem])] = []
        if !loose.isEmpty { result.append((section: nil, tasks: loose)) }
        for section in projectSections {
            result.append((section: section, tasks: own.filter { $0.sectionID == section.id }))
        }
        return result
    }

    func subtasks(of id: TaskID) -> [TaskItem] {
        tasks.filter { $0.parentID == id && !$0.isDeleted }.sortedForList()
    }

    func tasks(withLabel id: LabelID) -> [TaskItem] {
        openTasks.filter { $0.labelIDs.contains(id) }.sortedForList()
    }

    // MARK: - Counts

    var inboxCount: Int { inbox.count }
    var todayCount: Int { todayGroups.count }

    /// Open tasks of the project itself (not of its sub-projects), the rule of
    /// docs/design.md "Counts".
    func openCount(_ projectID: ProjectID) -> Int {
        openTasks.filter { $0.projectID == projectID }.count
    }

    func doneCount(_ projectID: ProjectID) -> Int {
        tasks.filter { $0.projectID == projectID && $0.isCompleted && !$0.isDeleted }.count
    }

    /// Done ÷ all, for the progress ring. `nil` for a project without tasks.
    func progress(_ projectID: ProjectID) -> Double? {
        let open = openCount(projectID)
        let done = doneCount(projectID)
        guard open + done > 0 else { return nil }
        return Double(done) / Double(open + done)
    }

    // MARK: - Search

    /// Titles and notes, case- and accent-insensitive, open tasks first.
    func search(_ query: String) -> (tasks: [TaskItem], projects: [Project]) {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return ([], []) }
        func matches(_ text: String?) -> Bool {
            text?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        let found = tasks.filter { !$0.isDeleted && (matches($0.title) || matches($0.notes)) }
        let ordered = found.filter { !$0.isCompleted }.sortedForList() + found.filter(\.isCompleted).sortedForList()
        return (Array(ordered.prefix(50)), projects.filter { matches($0.name) }.sortedForList())
    }

    // MARK: - Changes (in memory)

    func toggleCompletion(_ id: TaskID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        if tasks[index].isCompleted {
            tasks[index].completedAt = nil
            lastCompleted = nil
        } else {
            tasks[index].completedAt = Self.now
            lastCompleted = tasks[index]
        }
    }

    func undoLastCompletion() {
        guard let task = lastCompleted, let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[index].completedAt = nil
        lastCompleted = nil
    }

    func setDue(_ due: Due?, evening: Bool = false, for id: TaskID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].due = due
        extras[id, default: LabExtras()].evening = evening
    }

    func setPriority(_ priority: Int, for id: TaskID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].priority = priority
    }

    @discardableResult
    func add(_ draft: TaskDraft) -> TaskItem {
        let task = TaskItem(draft: draft, createdAt: Self.now)
        tasks.append(task)
        return task
    }
}

/// The prototype's own invented additions to the fixtures: a third section-bearing
/// project, sections with names, labels with names and colours, evening tasks,
/// deadlines, subtasks and some completed tasks for progress.
private struct LabSample {
    var projects: [Project] = []
    var tasks: [TaskItem] = []
    var sections: [LabSection] = []
    var labels: [LabLabel] = []
    var extras: [TaskID: LabExtras] = [:]

    init(language: FixtureLanguage, today: CalendarDay) {
        let de = language == .german
        func text(_ english: String, _ german: String) -> String { de ? german : english }
        let prefix = "lab-\(language.rawValue)"
        let home = Fixtures.SampleProject.home.id(language)
        let work = Fixtures.SampleProject.work.id(language)
        let health = ProjectID("\(prefix)-project-health")
        projects = [Project(id: health, name: text("Health", "Gesundheit"), position: 4_000, color: "#d6336c")]

        let meetings = Fixtures.meetingsSection(language)
        let launch = SectionID("\(prefix)-section-launch")
        let kitchen = SectionID("\(prefix)-section-kitchen")
        sections = [
            LabSection(id: meetings, projectID: work, name: text("Meetings", "Besprechungen"), position: 1),
            LabSection(id: launch, projectID: work, name: text("Launch", "Launch"), position: 2),
            LabSection(id: kitchen, projectID: home, name: text("Kitchen", "Küche"), position: 1),
        ]

        let errands = Fixtures.errandsLabel(language)
        let calls = LabelID("\(prefix)-label-calls")
        let quick = LabelID("\(prefix)-label-quick")
        labels = [
            LabLabel(id: errands, name: text("Errands", "Besorgungen"), color: "#f08c00"),
            LabLabel(id: calls, name: text("Calls", "Anrufe"), color: "#1098ad"),
            LabLabel(id: quick, name: text("Quick", "Schnell"), color: "#7048e8"),
        ]

        let created = Fixtures.referenceDate.addingTimeInterval(-86_400 * 10)
        let done = Fixtures.referenceDate.addingTimeInterval(-86_400)
        var order = 100
        func add(
            _ name: String,
            _ title: String,
            project: ProjectID? = nil,
            section: SectionID? = nil,
            parent: TaskID? = nil,
            due: Due? = nil,
            priority: Int = TaskItem.defaultPriority,
            labels: [LabelID] = [],
            notes: String? = nil,
            completed: Bool = false,
            evening: Bool = false,
            deadline: CalendarDay? = nil
        ) {
            order += 1
            let id = TaskID("\(prefix)-\(name)")
            tasks.append(
                TaskItem(
                    id: id, title: title, notes: notes, due: due, priority: priority, labelIDs: labels,
                    completedAt: completed ? done : nil, projectID: project, sectionID: section, parentID: parent,
                    createdAt: created, position: Double(order * 1_000)))
            if evening || deadline != nil {
                extras[id] = LabExtras(evening: evening, deadline: deadline)
            }
        }

        // Inbox: two more thoughts waiting to be sorted.
        add("gift", text("Gift idea for the neighbours' housewarming", "Geschenkidee für die Einweihung der Nachbarn"))
        add("phone-plan", text("Look into a cheaper phone plan", "Günstigeren Handytarif suchen"))

        // This Evening.
        add("call-parents", text("Call the parents", "Eltern anrufen"), due: .allDay(today), labels: [calls],
            evening: true)
        add("gym-bag", text("Pack the gym bag for tomorrow", "Sporttasche für morgen packen"), project: health,
            due: .allDay(today), evening: true)

        // Work › Launch, with a deadline-only task.
        add("release-notes", text("Write the release notes", "Versionshinweise schreiben"), project: work,
            section: launch, due: .allDay(today.adding(days: 2)), priority: 2)
        add("store-screens", text("Check the App Store screenshots", "App-Store-Screenshots prüfen"), project: work,
            section: launch, labels: [quick], deadline: today.adding(days: 4))
        add("launch-room", text("Book a room for the launch party", "Raum für die Launch-Feier buchen"),
            project: work, section: launch, due: .floating(today.adding(days: 5), hour: 14), labels: [calls])
        add("flights", text("Book flights to the offsite", "Flüge zur Klausur buchen"), project: work, completed: true)
        add("agenda", text("Send the agenda", "Tagesordnung verschicken"), project: work, section: meetings,
            completed: true)

        // Subtasks of "Prepare slides for the quarterly review" (a fixture task).
        let slides = Fixtures.SampleTask.prepareSlides.id(language)
        add("slides-numbers", text("Collect the numbers", "Zahlen sammeln"), project: work, parent: slides,
            completed: true)
        add("slides-outline", text("Draft the outline", "Gliederung entwerfen"), project: work, parent: slides)
        add("slides-rehearse", text("Rehearse once", "Einmal proben"), project: work, parent: slides)

        // Home › Kitchen.
        add("order-tap", text("Order a new kitchen tap", "Neuen Küchenwasserhahn bestellen"), project: home,
            section: kitchen, due: .allDay(today.adding(days: 1)), labels: [errands])
        add("measure", text("Measure the cabinet", "Schrank ausmessen"), project: home, section: kitchen,
            labels: [quick])
        add("bike-light", text("Fix the bike light", "Fahrradlicht reparieren"), project: home, completed: true)

        // Health.
        add("check-up", text("Book a check-up", "Vorsorgetermin vereinbaren"), project: health,
            due: .allDay(today.adding(days: 9)), labels: [calls])

        // A deadline on a fixture task: due yesterday, must be done today.
        extras[Fixtures.SampleTask.expenseReport.id(language)] = LabExtras(deadline: today)
    }
}
