#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

enum MacWindowID {
    static let main = "main"
    static let quickEntry = "quick-entry"
}

/// Opens what `--screen` asks for: the main window on a destination, or the Settings
/// window (and closes the main window, so the screenshot shows Settings alone).
struct MacLaunchRouter: View {
    let store: LabStore
    let screen: LabScreen

    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        if screen == .macSettings {
            Color.clear
                .frame(width: 10, height: 10)
                .task {
                    openSettings()
                    dismissWindow(id: MacWindowID.main)
                }
        } else {
            MacMainWindow(store: store, initial: initialSelection)
        }
    }

    private var initialSelection: MacDestination {
        switch screen {
        case .macProject: .project(Fixtures.SampleProject.work.id(store.language))
        case .macUpcoming: .upcoming
        default: .today
        }
    }
}

enum MacDestination: Hashable {
    case inbox
    case today
    case upcoming
    case project(ProjectID)
    case label(LabelID)
}

/// The Mac main window (docs/ux-concept.md §2 Mac): the system's floating glass
/// sidebar, the list, the task in the inspector; a unified toolbar with title and
/// subtitle, New Task (prominent glass), the inspector toggle and search.
struct MacMainWindow: View {
    let store: LabStore

    @State private var selection: MacDestination?
    @State private var selectedTask: TaskID?
    @State private var showsInspector = true
    @State private var searchText = ""
    @State private var isAdding = false

    @Environment(\.openWindow) private var openWindow

    init(store: LabStore, initial: MacDestination) {
        self.store = store
        _selection = State(initialValue: initial)
        let first: TaskID? = switch initial {
        case .project: LabStore.detailTaskID(store.language)
        default: Fixtures.SampleTask.expenseReport.id(store.language)
        }
        _selectedTask = State(initialValue: first)
    }

    var body: some View {
        NavigationSplitView {
            MacSidebar(store: store, selection: $selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            MacTaskList(store: store, destination: selection ?? .today, selection: $selectedTask)
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .inspector(isPresented: $showsInspector) {
                    MacInspector(store: store, taskID: selectedTask)
                        .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            isAdding = true
                        } label: {
                            Label { Text(lab: "New Task") } icon: { Image(systemName: Symbol.add) }
                        }
                        .buttonStyle(.glassProminent)
                        .help(Text(lab: "New Task (⌘N)"))
                        .popover(isPresented: $isAdding, arrowEdge: .bottom) {
                            MacQuickEntryContent(store: store, isPopover: true) { isAdding = false }
                                .frame(width: 440)
                        }
                    }
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showsInspector.toggle()
                        } label: {
                            Label { Text(lab: "Inspector") } icon: { Image(systemName: "sidebar.trailing") }
                        }
                        .help(Text(lab: "Show or hide the inspector (⌥⌘I)"))
                    }
                }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: Text(lab: "Search"))
    }

    private var title: Text {
        switch selection ?? .today {
        case .inbox: Text(lab: "Inbox")
        case .today: Text(lab: "Today")
        case .upcoming: Text(lab: "Upcoming")
        case let .project(id): Text(verbatim: store.project(id)?.name ?? "")
        case let .label(id): Text(verbatim: store.labels.first { $0.id == id }?.name ?? "")
        }
    }

    private var subtitle: Text {
        switch selection ?? .today {
        case .inbox: Text(lab: "\(store.inboxCount) to sort")
        case .today:
            Text(lab: "\(LabStore.now.formatted(.dateTime.weekday(.wide).day().month(.wide))) · \(store.todayCount) open")
        case .upcoming: Text(lab: "Next 14 days")
        case let .project(id): Text(lab: "\(store.openCount(id)) open · \(store.doneCount(id)) done")
        case .label: Text(verbatim: "")
        }
    }
}

struct MacSidebar: View {
    let store: LabStore
    @Binding var selection: MacDestination?

    var body: some View {
        List(selection: $selection) {
            Section {
                Label { Text(lab: "Inbox") } icon: { Image(systemName: Symbol.inbox).foregroundStyle(.iris) }
                    .badge(store.inboxCount)
                    .tag(MacDestination.inbox)
                Label { Text(lab: "Today") } icon: { Image(systemName: "sun.max.fill").foregroundStyle(.orange) }
                    .badge(store.todayCount)
                    .tag(MacDestination.today)
                Label { Text(lab: "Upcoming") } icon: { Image(systemName: Symbol.upcoming).foregroundStyle(.red) }
                    .tag(MacDestination.upcoming)
            }
            Section {
                ForEach(store.projectTree) { entry in
                    Label {
                        Text(verbatim: entry.project.name)
                    } icon: {
                        ProjectGlyph(color: entry.project.color, progress: store.progress(entry.project.id))
                    }
                    .padding(.leading, CGFloat(entry.depth) * 14)
                    .badge(store.openCount(entry.project.id))
                    .tag(MacDestination.project(entry.project.id))
                }
            } header: {
                Text(lab: "Projects")
            }
            Section {
                ForEach(store.labels) { label in
                    Label {
                        Text(verbatim: label.name)
                    } icon: {
                        Image(systemName: "tag.fill").foregroundStyle(UserColor.color(label.color) ?? .secondary)
                    }
                    .tag(MacDestination.label(label.id))
                }
            } header: {
                Text(lab: "Labels")
            }
        }
        .listStyle(.sidebar)
    }
}

struct MacTaskList: View {
    let store: LabStore
    let destination: MacDestination
    @Binding var selection: TaskID?

    var body: some View {
        List(selection: $selection) {
            switch destination {
            case .inbox:
                rows(store.inbox, context: .inbox)
            case .today:
                let groups = store.todayGroups
                if !groups.overdue.isEmpty {
                    Section { rows(groups.overdue, context: .today) } header: { Text(lab: "Overdue").labSectionHeader() }
                }
                Section { rows(groups.day, context: .today) } header: {
                    if !groups.overdue.isEmpty { Text(lab: "Today").labSectionHeader() }
                }
                if !groups.evening.isEmpty {
                    Section { rows(groups.evening, context: .today) } header: {
                        Label { Text(lab: "This Evening") } icon: {
                            Image(systemName: Symbol.evening).foregroundStyle(.indigo)
                        }
                        .labSectionHeader()
                    }
                }
            case .upcoming:
                ForEach(store.upcomingDays.filter { !$0.tasks.isEmpty }) { day in
                    Section {
                        rows(day.tasks, context: .upcomingDay)
                    } header: {
                        DayHeader(day: day.day, today: store.today)
                    }
                }
            case let .project(id):
                ForEach(Array(store.groups(in: id).enumerated()), id: \.offset) { _, group in
                    Section {
                        rows(group.tasks, context: .project)
                    } header: {
                        if let section = group.section {
                            MacSectionHeading(name: section.name, count: group.tasks.count)
                        }
                    }
                }
            case let .label(id):
                rows(store.tasks(withLabel: id), context: .everywhere)
            }
        }
        .listStyle(.inset)
    }

    private func rows(_ tasks: [TaskItem], context: RowContext) -> some View {
        ForEach(tasks) { task in
            LabTaskRow(task: task, store: store, context: context)
                .tag(task.id)
                .padding(.vertical, 2)
                .contextMenu {
                    Button {
                        store.toggleCompletion(task.id)
                    } label: {
                        Text(lab: "Complete")
                    }
                    Menu {
                        QuickWhenMenu(store: store, taskID: task.id)
                    } label: {
                        Text(lab: "Schedule")
                    }
                }
        }
    }
}

struct MacSectionHeading: View {
    let name: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: name)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            Text(verbatim: "\(count)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.top, Spacing.small)
    }
}

/// Today, This Evening, Tomorrow, Next Week, No Date in Mac menus.
struct QuickWhenMenu: View {
    let store: LabStore
    let taskID: TaskID

    var body: some View {
        Button { store.setDue(.allDay(store.today), for: taskID) } label: { Text(lab: "Today") }
        Button { store.setDue(.allDay(store.today), evening: true, for: taskID) } label: { Text(lab: "This Evening") }
        Button { store.setDue(.allDay(store.today.adding(days: 1)), for: taskID) } label: { Text(lab: "Tomorrow") }
        Button { store.setDue(.allDay(store.today.adding(days: 5)), for: taskID) } label: { Text(lab: "Next Week") }
        Divider()
        Button { store.setDue(nil, for: taskID) } label: { Text(lab: "No Date") }
    }
}

/// The selected task in the inspector: the same document layout as the iPhone detail.
struct MacInspector: View {
    let store: LabStore
    let taskID: TaskID?

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    var body: some View {
        if let taskID, let task = store.task(taskID) {
            let project = store.project(task.projectID)
            let subtasks = store.subtasks(of: task.id)
            Form {
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                        CompletionCircle(isCompleted: task.isCompleted, priority: task.priority) {
                            store.toggleCompletion(task.id)
                        }
                        Text(verbatim: task.title)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(verbatim: task.notes ?? "")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                }
                if !subtasks.isEmpty {
                    Section {
                        ForEach(subtasks) { subtask in
                            HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                                CompletionCircle(isCompleted: subtask.isCompleted, priority: subtask.priority) {
                                    store.toggleCompletion(subtask.id)
                                }
                                Text(verbatim: subtask.title)
                                    .strikethrough(subtask.isCompleted, color: .secondary)
                            }
                        }
                    } header: {
                        Text(lab: "Subtasks")
                    }
                }
                Section {
                    LabeledContent {
                        if let due = task.due {
                            Text(
                                verbatim: DuePresentation(
                                    due: due, now: LabStore.now, calendar: calendar, locale: locale,
                                    isCompleted: task.isCompleted
                                ).displayText)
                        } else {
                            Text(lab: "Anytime")
                        }
                    } label: {
                        Text(lab: "When")
                    }
                    LabeledContent {
                        if let deadline = store.extra(for: task).deadline, let date = deadline.start(in: calendar) {
                            Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                        } else {
                            Text(lab: "None")
                        }
                    } label: {
                        Text(lab: "Deadline")
                    }
                    Picker(selection: Binding(get: { task.priority }, set: { store.setPriority($0, for: task.id) })) {
                        ForEach(1...4, id: \.self) { level in
                            (level == 4 ? Text(lab: "No priority") : Text(lab: "Priority \(level)")).tag(level)
                        }
                    } label: {
                        Text(lab: "Priority")
                    }
                    LabeledContent {
                        HStack(spacing: 6) {
                            ColorDot(color: project?.color)
                            Text(verbatim: project?.name ?? "")
                        }
                    } label: {
                        Text(lab: "Project")
                    }
                    LabeledContent {
                        Text(verbatim: store.labels(for: task).map(\.name).joined(separator: ", "))
                    } label: {
                        Text(lab: "Labels")
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView {
                Label { Text(lab: "No Selection") } icon: { Image(systemName: "checklist") }
            } description: {
                Text(lab: "Select a task to see its details.")
            }
        }
    }
}
#endif
