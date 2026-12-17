import Foundation
import Observation
import OpenTodoFeatures
import OpenTodoModel

/// A project of the fake data: enough to fill a sidebar like the app's (parents with
/// sub-projects, a long name, a project the user may only view, an archived one).
struct SpikeProject: Identifiable, Hashable {
    let id: ProjectID
    let name: String
    let colorName: String
    var progress: Double
    var children: [SpikeProject] = []
    var isReadOnly = false
}

struct SpikeLabel: Identifiable, Hashable {
    let id: LabelID
    let name: String
    /// `nil`: a label without a colour of its own (the app's secondary label colour).
    let colorName: String?
}

struct SpikeTask: Identifiable, Hashable {
    let id: TaskID
    var title: String
    var projectID: ProjectID?
    var labelIDs: [LabelID] = []
    var list: Destination?
}

/// The lists, counts and drops of the spike. Plain data, no repository.
@MainActor @Observable
final class SpikeStore {
    var projects: [SpikeProject]
    let archived: [SpikeProject]
    let labels: [SpikeLabel]
    var tasks: [SpikeTask]
    /// What the last drop on a sidebar row or tab did, for the UI tests and screenshots.
    var lastDrop = "none"

    init() {
        let projects = [
            SpikeProject(
                id: "p-home", name: "Home", colorName: "orange", progress: 0.3,
                children: [
                    SpikeProject(id: "p-garden", name: "Garden", colorName: "green", progress: 0.5),
                    SpikeProject(
                        id: "p-renovation", name: "Renovation of the old farmhouse kitchen", colorName: "brown",
                        progress: 0.1),
                ]),
            SpikeProject(
                id: "p-work", name: "Work", colorName: "blue", progress: 0.6,
                children: [SpikeProject(id: "p-planning", name: "Quarterly planning", colorName: "teal", progress: 0.2)]),
            SpikeProject(id: "p-club", name: "Book club (view only)", colorName: "purple", progress: 0.8, isReadOnly: true),
        ]
        self.projects = projects
        archived = [SpikeProject(id: "p-trip", name: "Summer trip 2025", colorName: "gray", progress: 1)]
        labels = [
            SpikeLabel(id: "l-errands", name: "errands", colorName: "red"),
            SpikeLabel(id: "l-calls", name: "calls", colorName: "blue"),
            SpikeLabel(id: "l-waiting", name: "waiting", colorName: nil),
        ]
        var tasks: [SpikeTask] = [
            SpikeTask(id: "t-inbox-1", title: "Call the plumber", list: .inbox),
            SpikeTask(id: "t-inbox-2", title: "Return library books", labelIDs: ["l-errands"], list: .inbox),
            SpikeTask(id: "t-inbox-3", title: "Ideas for the garden party", list: .inbox),
            SpikeTask(id: "t-today-1", title: "Water the tomatoes", projectID: "p-garden", list: .today),
            SpikeTask(id: "t-today-2", title: "Send the quarterly numbers", projectID: "p-planning", list: .today),
            SpikeTask(id: "t-today-3", title: "Buy tiles", projectID: "p-renovation", labelIDs: ["l-errands"], list: .today),
            SpikeTask(id: "t-today-4", title: "Ask Sam about the meeting", labelIDs: ["l-calls", "l-waiting"], list: .today),
            SpikeTask(id: "t-up-1", title: "Dentist", list: .upcoming),
            SpikeTask(id: "t-up-2", title: "Book club: chapter 4", projectID: "p-club", list: .upcoming),
        ]
        for (index, project) in Self.flatten(projects).enumerated() {
            for number in 1...(2 + index % 3) {
                tasks.append(SpikeTask(id: TaskID("t-\(project.id.rawValue)-\(number)"), title: "\(project.name) step \(number)", projectID: project.id))
            }
        }
        self.tasks = tasks
    }

    static func flatten(_ projects: [SpikeProject]) -> [SpikeProject] {
        projects.flatMap { [$0] + $0.children }
    }

    var allProjects: [SpikeProject] { Self.flatten(projects) + archived }

    func project(_ id: ProjectID) -> SpikeProject? { allProjects.first { $0.id == id } }
    func label(_ id: LabelID) -> SpikeLabel? { labels.first { $0.id == id } }
    func task(_ id: TaskID) -> SpikeTask? { tasks.first { $0.id == id } }

    func tasks(in list: Destination) -> [SpikeTask] { tasks.filter { $0.list == list } }
    func tasks(inProject id: ProjectID) -> [SpikeTask] { tasks.filter { $0.projectID == id } }
    func tasks(withLabel id: LabelID) -> [SpikeTask] { tasks.filter { $0.labelIDs.contains(id) } }

    func openCount(_ project: ProjectID) -> Int { tasks(inProject: project).count }
    func count(_ label: LabelID) -> Int { tasks(withLabel: label).count }
    var inboxCount: Int { tasks(in: .inbox).count }
    var todayCount: Int { tasks(in: .today).count }

    /// A task dropped on a project's row or tab moves there; on the Inbox it leaves its
    /// project (as `lists.drop(task, onProject:)` in the app). A view-only project refuses.
    func drop(_ rawIDs: [String], onProject project: ProjectID?) {
        for raw in rawIDs {
            let id = TaskID(raw)
            guard let index = tasks.firstIndex(where: { $0.id == id }) else { continue }
            if let project, self.project(project)?.isReadOnly == true {
                lastDrop = "refused \(raw) → \(project.rawValue)"
                continue
            }
            tasks[index].projectID = project
            if project == nil { tasks[index].list = .inbox }
            lastDrop = "\(raw) → \(project?.rawValue ?? "inbox")"
        }
    }
}

/// How a launch shows the shell: set with launch arguments (`-spike.select project:p-garden`),
/// so each screenshot starts from a known state.
struct SpikeConfig {
    /// The sidebar item to start on: `inbox`, `today`, `project:p-garden`, `label:l-calls`, ...
    var select: String
    /// A task to open on top of the selected list.
    var task: String?
    /// iPhone tab bar placement (iOS 27): `off` (the default), `always` or `regular`.
    var iphoneSidebar: String
    /// Hide the tab sidebar while a task is open in a narrow window, through UIKit.
    var hideSidebarForInspector: Bool
    /// Keep the tab bar's bottom accessory on while the sidebar shows.
    var accessoryInSidebar: Bool
    /// A parent with sub-projects as a nested `TabSection`.
    var nestedSections: Bool
    /// The app's `SidebarStyle`: `clear`, `color` or `compact`.
    var sidebarStyle: String
    /// A scene trait override at launch: `compact` or `regular`.
    var forceSizeClass: String?
    /// iPadOS's own default, the top tab bar, instead of the sidebar.
    var ipadStartsInTabBar: Bool
    /// `tile`: `UITabBarController.Sidebar.preferredLayout = .tile` through UIKit, so the
    /// sidebar takes its own space (SwiftUI has no API; iOS resolves `automatic` to overlap).
    var sidebarLayout: String?
    /// How tabs stay out of the iPhone's tab bar: `placement`, `visibility` or `conditional`
    /// (see `TabContent.sidebarOnly`).
    var sidebarOnlyMode: String
    /// The automatic tab view style instead of `.sidebarAdaptable` (today's PhoneTabs).
    var plainStyle: Bool
    /// Renew the Projects tab's stack when the presentation changes (see ShellColumn).
    var renewsProjectsStack: Bool

    static let current: SpikeConfig = {
        let defaults = UserDefaults.standard
        return SpikeConfig(
            select: defaults.string(forKey: "spike.select") ?? "today",
            task: defaults.string(forKey: "spike.task"),
            iphoneSidebar: defaults.string(forKey: "spike.iphoneSidebar") ?? "off",
            hideSidebarForInspector: defaults.bool(forKey: "spike.hideSidebarForInspector"),
            accessoryInSidebar: defaults.bool(forKey: "spike.accessoryInSidebar"),
            nestedSections: defaults.bool(forKey: "spike.nestedSections"),
            sidebarStyle: defaults.string(forKey: "spike.sidebarStyle") ?? "clear",
            forceSizeClass: defaults.string(forKey: "spike.forceSizeClass"),
            ipadStartsInTabBar: defaults.bool(forKey: "spike.ipadStartsInTabBar"),
            sidebarLayout: defaults.string(forKey: "spike.sidebarLayout"),
            sidebarOnlyMode: defaults.string(forKey: "spike.sidebarOnly") ?? "placement",
            plainStyle: defaults.bool(forKey: "spike.plainStyle"),
            renewsProjectsStack: defaults.object(forKey: "spike.renewsProjectsStack") as? Bool ?? true)
    }()

    /// The navigation state a launch starts from, built with the app's own transitions.
    func initialNavigation() -> NavigationState {
        var state = NavigationState()
        let parts = select.split(separator: ":", maxSplits: 1).map(String.init)
        let item: WideSidebarItem? =
            switch parts.first {
            case "inbox": .inbox
            case "today": .today
            case "upcoming": .upcoming
            case "projects": .projects
            case "search": .search
            case "assigned": .assigned
            case "filters": .filters
            case "reporting": .reporting
            case "completed": .completed
            case "trash": .trash
            case "project": parts.count == 2 ? .project(ProjectID(parts[1])) : nil
            case "label": parts.count == 2 ? .label(LabelID(parts[1])) : nil
            default: nil
            }
        if let item { state = state.selectingWideSidebarItem(item) }
        if let task { state.inspectWideTask(TaskID(task)) }
        return state
    }
}
