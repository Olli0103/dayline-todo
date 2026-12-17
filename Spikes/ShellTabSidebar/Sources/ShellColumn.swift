import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// One tab's content: the list with its own navigation stack and, at regular width, the
/// open task in an inspector beside it (the `HStack` of E-6). Question 3 of the spike.
///
/// Whether a task is pushed or inspected follows the size class, read here, nearest the
/// decision. The `NavigationStack` is the first child of the `HStack` in both cases, so a
/// resize keeps the list's stack (its identity, scroll position and pushed lists); only the
/// task's detail moves between the stack and the inspector.
struct ShellColumn: View {
    let item: WideSidebarItem
    @Binding var navigation: NavigationState
    /// The selection follows the sidebar's rows (see ``UnifiedShell``).
    let usesSidebar: Bool
    @Environment(SpikeStore.self) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(SidebarProbe.self) private var probe
    /// E-6: the inspector grows with Dynamic Type, up to a cap.
    @ScaledMetric(relativeTo: .body) private var inspectorWidth: CGFloat = 340

    var body: some View {
        HStack(spacing: 0) {
            NavigationStack(path: path) {
                ListScreen(item: item, open: open)
                    .navigationDestination(for: ListRoute.self) { route in
                        destination(route)
                    }
                    .toolbar { RootToolbar() }
            }
            // The Projects tab's path differs between the presentations (a project is a row
            // of its own beside the sidebar, the first route of this stack with the tab
            // bar). Kept, its stack wrote its old empty path back when the sidebar became
            // the tab bar and the project and task were gone. This new identity per
            // presentation was the attempted fix and did NOT stop that write (see README,
            // question 2); the app would need WideSidebarLayout's stale-write guard per tab
            // stack. The other tabs have the same path in both and keep their stack.
            .id(item == .projects && SpikeConfig.current.renewsProjectsStack ? usesSidebar : false)
            .safeAreaBar(edge: .bottom) {
                // The column's own Add Task bar beside the sidebar (WideCaptureBar).
                if usesSidebar { WideCaptureBarStub() }
            }
            if inspects, let task = navigation.openTask {
                Divider()
                NavigationStack {
                    TaskDetail(id: task)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    navigation.inspectWideTask(nil)
                                } label: {
                                    Label { Text("Close Task") } icon: { Image(systemName: "xmark") }
                                }
                                .accessibilityIdentifier("wide-inspector-close")
                            }
                        }
                }
                .id(task)
                .frame(width: min(inspectorWidth, 520))
                .accessibilityIdentifier("wide-inspector")
            }
        }
        .reportsTabPlacement()
    }

    /// Inspector at regular width, a pushed detail at compact width (the app's rule).
    private var inspects: Bool { horizontalSizeClass == .regular && isShown }

    /// This column is the one on screen (a tab's content stays alive when it is not).
    private var isShown: Bool {
        if usesSidebar { return (navigation.wideSidebarItem ?? .projects) == item }
        return WideSidebarItem(tab: navigation.selection) == item
    }

    /// With the sidebar: what the column pushes on the row's list (no task: that is the
    /// inspector's). With the tab bar: the tab's whole path, task included.
    private var path: Binding<[ListRoute]> {
        Binding {
            if usesSidebar {
                guard isShown else { return [] }
                let column = navigation.wideColumnPath
                // At compact width with the sidebar (an iPhone with the sidebar placement)
                // the task is pushed after all.
                if horizontalSizeClass != .regular, let task = navigation.openTask { return column + [.task(task)] }
                return column
            }
            guard let tab = item.tab else { return [] }
            let full = navigation.path(for: tab)
            // The tab bar at regular width (an iPhone in landscape without the sidebar
            // placement): the task is in the inspector, not pushed.
            if inspects, case .task? = full.last { return Array(full.dropLast()) }
            return full
        } set: { path in
            probe.logSelectionWrite("path \(item)=\(path.count)", sidebar: usesSidebar)
            if usesSidebar {
                guard isShown else { return }
                navigation.setWideColumnPath(path)
            } else if let tab = item.tab {
                if inspects, let task = navigation.openTask {
                    navigation.setPath(path + [.task(task)], for: tab)
                } else {
                    navigation.setPath(path, for: tab)
                }
            }
        }
    }

    private func open(_ task: TaskID) {
        if horizontalSizeClass == .regular {
            navigation.inspectWideTask(task)
        } else if usesSidebar {
            navigation.setWideColumnPath(navigation.wideColumnPath + [.task(task)])
        } else if let tab = item.tab {
            navigation.setPath(navigation.path(for: tab) + [.task(task)], for: tab)
        }
    }

    @ViewBuilder
    private func destination(_ route: ListRoute) -> some View {
        switch route {
        case let .project(id): ListScreen(item: .project(id), open: open)
        case let .label(id): ListScreen(item: .label(id), open: open)
        case .completed: ListScreen(item: .completed, open: open)
        case .trash: ListScreen(item: .trash, open: open)
        case .assigned: ListScreen(item: .assigned, open: open)
        case .filters: ListScreen(item: .filters, open: open)
        case .reporting: ListScreen(item: .reporting, open: open)
        case .projectOverview: ListScreen(item: .projects, open: open)
        case let .task(id): TaskDetail(id: id)
        }
    }
}

/// A list of the fake data, with the rows the real screens would have.
struct ListScreen: View {
    let item: WideSidebarItem
    let open: (TaskID) -> Void
    @Environment(SpikeStore.self) private var store

    var body: some View {
        List {
            if item == .projects {
                Section {
                    ForEach(SpikeStore.flatten(store.projects)) { project in
                        NavigationLink(value: ListRoute.project(project.id)) {
                            Text(verbatim: project.name)
                        }
                    }
                    NavigationLink(value: ListRoute.completed) { Text("Completed") }
                    NavigationLink(value: ListRoute.trash) { Text("Trash") }
                    NavigationLink(value: ListRoute.assigned) { Text("Assigned to Me") }
                } header: {
                    Text("Projects")
                }
                Section {
                    ForEach(store.labels) { label in
                        NavigationLink(value: ListRoute.label(label.id)) { Text(verbatim: label.name) }
                    }
                } header: {
                    Text("Labels")
                }
            }
            Section {
                ForEach(tasks) { task in
                    Button {
                        open(task.id)
                    } label: {
                        Text(verbatim: task.title).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .draggable(task.id.rawValue)
                    .accessibilityIdentifier("row-\(task.id.rawValue)")
                }
            } footer: {
                StateCaption()
            }
        }
        .navigationTitle(Text(verbatim: title))
    }

    private var tasks: [SpikeTask] {
        switch item {
        case .inbox: store.tasks(in: .inbox)
        case .today: store.tasks(in: .today)
        case .upcoming: store.tasks(in: .upcoming)
        case let .project(id): store.tasks(inProject: id)
        case let .label(id): store.tasks(withLabel: id)
        case .search, .projects, .filters, .reporting, .completed, .trash, .assigned: Array(store.tasks.prefix(3))
        }
    }

    private var title: String {
        switch item {
        case .inbox: "Inbox"
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .assigned: "Assigned to Me"
        case .filters: "Filters & Labels"
        case .reporting: "Reporting"
        case .search: "Search"
        case .projects: "Projects"
        case let .project(id): store.project(id)?.name ?? id.rawValue
        case let .label(id): store.label(id)?.name ?? id.rawValue
        case .completed: "Completed"
        case .trash: "Trash"
        }
    }
}

struct TaskDetail: View {
    let id: TaskID
    @Environment(SpikeStore.self) private var store
    @Environment(SpikeContinuity.self) private var continuity
    @State private var note = ""

    var body: some View {
        Form {
            Section {
                Text(verbatim: store.task(id)?.title ?? id.rawValue).font(.title3.bold())
                TextField(text: $note) { Text(verbatim: "Notes") }
                Button {
                    continuity.sheet = .when
                } label: {
                    Text(verbatim: "When…")
                }
                .accessibilityIdentifier("detail-when")
            } footer: {
                StateCaption()
            }
        }
        .navigationTitle(Text(verbatim: "Task"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("task-detail-\(id.rawValue)")
    }
}

/// The navigation state and what the tab view reports, under every list: the evidence in
/// each screenshot that the one ``NavigationState`` drives both presentations.
struct StateCaption: View {
    @Environment(NavigationModel.self) private var model
    @Environment(SidebarProbe.self) private var probe
    @Environment(SpikeStore.self) private var store

    var body: some View {
        Text(verbatim: model.summary + "\n" + probe.summary + "\ndrop=" + store.lastDrop)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .dynamicTypeSize(...DynamicTypeSize.large)
            .accessibilityIdentifier("state-caption")
    }
}

private struct RootToolbar: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {} label: { Label { Text("Notifications") } icon: { Image(systemName: "bell") } }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {} label: { Label { Text("Account") } icon: { Image(systemName: "person.crop.circle") } }
        }
        ToolbarItem(placement: .topBarTrailing) {
            SizeClassMenu()
        }
    }
}

/// The capture bar of the list column beside the sidebar (WideCaptureBar in the app).
private struct WideCaptureBarStub: View {
    var body: some View {
        HStack {
            Button {} label: { Label { Text("Undo") } icon: { Image(systemName: "arrow.uturn.backward") } }
            Spacer()
            Button {} label: { Label { Text("Add Task") } icon: { Image(systemName: "plus") } }
        }
        .padding(.horizontal)
        .frame(maxWidth: 520, minHeight: 48)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityIdentifier("wide-capture-bar")
    }
}
