#if os(iOS)
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

enum PhoneTab: Hashable {
    case inbox
    case today
    case upcoming
    case projects
    case search
}

enum PhoneRoute: Hashable {
    case project(ProjectID)
    case label(LabelID)
    case task(TaskID)
}

/// The iPhone concept shell (docs/ux-concept.md §2): the system's floating glass tab
/// bar (Inbox · Today · Upcoming · Projects, Search apart), minimising on scroll, with
/// the Add task control in the bottom accessory. The account button on every root
/// screen opens Settings.
struct PhoneShell: View {
    let store: LabStore

    @State private var tab: PhoneTab
    @State private var inboxPath: [PhoneRoute] = []
    @State private var todayPath: [PhoneRoute] = []
    @State private var upcomingPath: [PhoneRoute] = []
    @State private var projectsPath: [PhoneRoute] = []
    @State private var searchPath: [PhoneRoute] = []
    @State private var searchText: String
    @State private var isAdding: Bool
    @State private var isShowingSettings: Bool
    @State private var scheduling: SchedulingRequest?
    @State private var undoTask: TaskItem?
    @Namespace private var transitions

    init(store: LabStore, screen: LabScreen) {
        self.store = store
        var tab = PhoneTab.today
        var projectsPath: [PhoneRoute] = []
        var todayPath: [PhoneRoute] = []
        switch screen {
        case .iphoneInbox: tab = .inbox
        case .iphoneUpcoming: tab = .upcoming
        case .iphoneProjects: tab = .projects
        case .iphoneProject:
            tab = .projects
            projectsPath = [.project(Fixtures.SampleProject.work.id(store.language))]
        case .iphoneDetail:
            todayPath = [.task(LabStore.detailTaskID(store.language))]
        case .iphoneSearch: tab = .search
        default: break
        }
        _tab = State(initialValue: tab)
        _projectsPath = State(initialValue: projectsPath)
        _todayPath = State(initialValue: todayPath)
        _searchText = State(initialValue: screen == .iphoneSearch ? "plan" : "")
        _isAdding = State(initialValue: screen == .iphoneQuickAdd)
        _isShowingSettings = State(initialValue: screen == .iphoneSettings)
        _scheduling = State(
            initialValue: screen == .iphoneWhen ? SchedulingRequest(id: LabStore.detailTaskID(store.language)) : nil)
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab(value: PhoneTab.inbox) {
                stack($inboxPath) { InboxScreen(store: store, actions: actions) }
            } label: {
                Label { Text(lab: "Inbox") } icon: { Image(systemName: Symbol.inbox) }
            }
            .badge(store.inboxCount)

            Tab(value: PhoneTab.today) {
                stack($todayPath) { TodayScreen(store: store, actions: actions) }
            } label: {
                Label { Text(lab: "Today") } icon: { Image(systemName: Symbol.today) }
            }
            .badge(store.todayCount)

            Tab(value: PhoneTab.upcoming) {
                stack($upcomingPath) { UpcomingScreen(store: store, actions: actions) }
            } label: {
                Label { Text(lab: "Upcoming") } icon: { Image(systemName: Symbol.upcoming) }
            }

            Tab(value: PhoneTab.projects) {
                stack($projectsPath) { ProjectsScreen(store: store, actions: actions) }
            } label: {
                Label { Text(lab: "Projects") } icon: { Image(systemName: Symbol.projects) }
            }

            Tab(value: PhoneTab.search, role: .search) {
                stack($searchPath) {
                    SearchScreen(store: store, query: searchText, actions: actions)
                }
                .searchable(text: $searchText, prompt: Text(lab: "Tasks, projects, labels"))
            } label: {
                Label { Text(lab: "Search") } icon: { Image(systemName: Symbol.search) }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            AddTaskAccessory(target: captureTarget, undoTask: undoTask) {
                isAdding = true
            } onUndo: {
                withAnimation(.snappy) {
                    store.undoLastCompletion()
                    undoTask = nil
                }
            }
            .matchedTransitionSource(id: "quick-add", in: transitions)
        }
        .sheet(isPresented: $isAdding) {
            QuickAddSheet(store: store, target: captureTarget, prefill: LaunchOptions.current.screen == .iphoneQuickAdd)
                .navigationTransition(.zoom(sourceID: "quick-add", in: transitions))
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsSheet(store: store)
        }
        .sheet(item: $scheduling) { request in
            WhenSheet(store: store, taskID: request.id)
        }
        .onChange(of: store.lastCompleted) { _, task in
            withAnimation(.snappy) { undoTask = task }
        }
        .task(id: undoTask) {
            guard undoTask != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            withAnimation(.snappy) { undoTask = nil }
        }
    }

    private var actions: PhoneActions {
        PhoneActions(
            showSettings: { isShowingSettings = true },
            schedule: { scheduling = SchedulingRequest(id: $0) },
            add: { isAdding = true })
    }

    /// Where a new task lands: the open project, else the tab's own context.
    private var captureTarget: CaptureTarget {
        let path: [PhoneRoute]
        switch tab {
        case .inbox: path = inboxPath
        case .today: path = todayPath
        case .upcoming: path = upcomingPath
        case .projects: path = projectsPath
        case .search: path = searchPath
        }
        for route in path.reversed() {
            if case let .project(id) = route, let project = store.project(id) { return .project(project) }
        }
        switch tab {
        case .today: return .today
        case .upcoming: return .tomorrow
        default: return .inbox
        }
    }

    private func stack<Root: View>(_ path: Binding<[PhoneRoute]>, @ViewBuilder root: () -> Root) -> some View {
        NavigationStack(path: path) {
            root()
                .navigationDestination(for: PhoneRoute.self) { route in
                    switch route {
                    case let .project(id):
                        ProjectScreen(store: store, projectID: id, actions: actions)
                    case let .label(id):
                        LabelScreen(store: store, labelID: id, actions: actions)
                    case let .task(id):
                        TaskDetailScreen(store: store, taskID: id, actions: actions)
                    }
                }
        }
    }
}

/// The task the When sheet is open for.
struct SchedulingRequest: Identifiable, Hashable {
    let id: TaskID
}

/// What root screens can ask the shell to do.
struct PhoneActions {
    var showSettings: () -> Void
    var schedule: (TaskID) -> Void
    var add: () -> Void
}

/// Where Quick Add saves: decided by the current context, shown in the accessory.
enum CaptureTarget: Hashable {
    case inbox
    case today
    case tomorrow
    case project(Project)

    var title: Text {
        switch self {
        case .inbox: Text(lab: "Inbox")
        case .today: Text(lab: "Today")
        case .tomorrow: Text(lab: "Tomorrow")
        case let .project(project): Text(verbatim: project.name)
        }
    }

    var symbol: String {
        switch self {
        case .inbox: Symbol.inbox
        case .today: Symbol.today
        case .tomorrow: Symbol.upcoming
        case .project: "circle.fill"
        }
    }
}

/// The bottom accessory: "Add task" with its target, or "Completed: … · Undo" for a
/// few seconds after a completion (kept while VoiceOver runs in the real app).
private struct AddTaskAccessory: View {
    let target: CaptureTarget
    let undoTask: TaskItem?
    let onAdd: () -> Void
    let onUndo: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        Group {
            if let undoTask {
                HStack(spacing: Spacing.small) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.iris)
                    Text(lab: "Completed: \(undoTask.title)")
                        .lineLimit(1)
                    Spacer(minLength: Spacing.small)
                    Button(action: onUndo) {
                        Text(lab: "Undo")
                            .fontWeight(.semibold)
                    }
                    .foregroundStyle(.iris)
                }
                .padding(.horizontal, Spacing.regular)
                .transition(.blurReplace)
            } else {
                Button(action: onAdd) {
                    HStack(spacing: Spacing.small) {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.iris)
                            .symbolRenderingMode(.hierarchical)
                        Text(lab: "Add task")
                            .fontWeight(.medium)
                        if placement != .inline {
                            Spacer(minLength: Spacing.small)
                            Label {
                                target.title
                            } icon: {
                                Image(systemName: target.symbol)
                            }
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, Spacing.regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(lab: "Add task"))
                .accessibilityValue(target.title)
                .transition(.blurReplace)
            }
        }
    }
}

/// The account button every root screen carries (top trailing), as in Apple's own
/// iOS 26 apps. It opens Settings; a sync problem shows as a badge on it.
struct AccountToolbarItem: ToolbarContent {
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: action) {
                AccountAvatar()
            }
            .accessibilityLabel(Text(lab: "Account and settings"))
        }
        .sharedBackgroundVisibility(.hidden)
    }
}
#endif
