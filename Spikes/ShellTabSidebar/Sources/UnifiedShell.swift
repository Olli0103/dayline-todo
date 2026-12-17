import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The candidate shell of WP-20: one `TabView` with `.sidebarAdaptable` for every width,
/// in place of today's size-class branch between `PhoneTabs` and `WideSidebarLayout`.
///
/// The tab bar keeps exactly the iPhone's five tabs (Inbox · Today · Upcoming · Projects,
/// Search in the search role). Everything else the app's sidebar has (Assigned to me,
/// Filters, Reporting, every project and sub-project, the labels, Archived, Completed and
/// Trash) is a tab that only the sidebar shows (`.sidebarOnly(config.sidebarOnlyMode)`).
///
/// ``NavigationState`` stays the one source of truth: the tab selection is a view of it.
/// With the sidebar the selection is ``NavigationState/wideSidebarItem`` (a project is the
/// Projects tab with the project as the first route), with the tab bar it is the selected
/// ``Destination``, exactly as `WideSidebarLayout` and `PhoneTabs` read it today.
struct UnifiedShell: View {
    @Environment(SpikeStore.self) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var navigation: NavigationState
    let config: SpikeConfig
    @State private var showsHelp = false
    @State private var sidebarProbe = SidebarProbe()
    @State private var visibility = WideSidebarVisibility(prefersSidebar: true)

    var body: some View {
        TabView(selection: selection) {
            Tab(value: WideSidebarItem.inbox) {
                column(.inbox)
            } label: {
                Label { Text("Inbox") } icon: { SidebarIcon.image(.inbox, style: config.sidebarStyle) }
            }
            .badge(store.inboxCount)
            .accessibilityIdentifier("wide-sidebar-inbox")
            // A task dropped here leaves its project (issue #336).
            .dropDestination(for: String.self) { ids in store.drop(ids, onProject: nil) }

            Tab(value: WideSidebarItem.today) {
                column(.today)
            } label: {
                Label { Text("Today") } icon: { SidebarIcon.image(.today, style: config.sidebarStyle) }
            }
            .badge(store.todayCount)
            .accessibilityIdentifier("wide-sidebar-today")

            Tab(value: WideSidebarItem.upcoming) {
                column(.upcoming)
            } label: {
                Label { Text("Upcoming") } icon: { SidebarIcon.image(.upcoming, style: config.sidebarStyle) }
            }
            .accessibilityIdentifier("wide-sidebar-upcoming")

            if includesSidebarOnlyTabs {
                Tab(value: WideSidebarItem.assigned) {
                    column(.assigned)
                } label: {
                    Label { Text("Assigned to Me") } icon: { Image(systemName: "person.crop.circle") }
                }
                .badge(2)
                .sidebarOnly(config.sidebarOnlyMode)
                .accessibilityIdentifier("wide-sidebar-assigned")

                Tab(value: WideSidebarItem.filters) {
                    column(.filters)
                } label: {
                    Label { Text("Filters & Labels") } icon: { SidebarIcon.image(.filters, style: config.sidebarStyle) }
                }
                .sidebarOnly(config.sidebarOnlyMode)
                .accessibilityIdentifier("wide-sidebar-filters")
            }

            Tab(value: WideSidebarItem.projects) {
                column(.projects)
            } label: {
                Label { Text("Projects") } icon: { SidebarIcon.image(.projects, style: config.sidebarStyle) }
            }
            .accessibilityIdentifier("wide-sidebar-projects")

            Tab(value: WideSidebarItem.search, role: .search) {
                column(.search)
            } label: {
                Label { Text("Search") } icon: { Image(systemName: "magnifyingglass") }
            }
            .accessibilityIdentifier("wide-sidebar-search")

            // TabContentBuilder takes at most ten children, like ViewBuilder once did.
            if includesSidebarOnlyTabs {
                Group {
                    projectsSection
                    labelsSection
                    archivedSection
                }
            }

            if includesSidebarOnlyTabs {
            TabSection {
                Tab(value: WideSidebarItem.completed) {
                    column(.completed)
                } label: {
                    Label { Text("Completed") } icon: { SidebarIcon.image(.completed, style: config.sidebarStyle) }
                }
                .accessibilityIdentifier("wide-sidebar-completed")
                Tab(value: WideSidebarItem.trash) {
                    column(.trash)
                } label: {
                    Label { Text("Trash") } icon: { SidebarIcon.image(.trash, style: config.sidebarStyle) }
                }
                .accessibilityIdentifier("wide-sidebar-trash")
            }
            .sidebarOnly(config.sidebarOnlyMode)
            }
        }
        .sidebarAdaptableUnless(SpikeConfig.current.plainStyle)
        // iPadOS opens a sidebar-adaptable tab view as the top tab bar; the app's iPad
        // layout starts with the sidebar (no effect on iPhone).
        .defaultAdaptableTabBarPlacement(SpikeConfig.current.ipadStartsInTabBar ? .tabBar : .sidebar)
        .iphoneTabBarPlacement(config.iphoneSidebar, isRegular: horizontalSizeClass == .regular)
        // Unchanged from PhoneTabs: the bar minimises while a list scrolls down, and the
        // accessory holds Add Task and Undo. With the sidebar the list column has its own
        // capture bar instead (WideCaptureBar), unless the launch asks to keep this one.
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: showsTabAccessory) {
            CaptureAccessory()
        }
        // The workspace switcher, which the app's sidebar has as its first row.
        .tabViewSidebarHeader {
            WorkspaceSwitcherStub()
        }
        // Help is not a list: a button under the rows, as the footer has it today.
        .tabViewSidebarBottomBar {
            Button {
                showsHelp = true
            } label: {
                Label { Text("Help") } icon: { SidebarIcon.image(.help, style: config.sidebarStyle) }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .accessibilityIdentifier("sidebar-help")
        }
        .sheet(isPresented: $showsHelp) {
            NavigationStack {
                Text(verbatim: "Help").navigationTitle(Text(verbatim: "Help"))
            }
        }
        // WideSidebarVisibility: hiding the sidebar while a task is open in a narrow window.
        // SwiftUI has no binding for the tab sidebar's visibility; this reaches the
        // UITabBarController that hosts the TabView (spike only, see README).
        .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.width } action: { width in
            visibility.layoutChanged(width: Double(width), sidebarWidth: SidebarProbe.assumedSidebarWidth)
            applySidebarVisibility()
        }
        .onChange(of: navigation.openTask != nil, initial: true) { _, isOpen in
            visibility.inspectorChanged(isShown: isOpen)
            applySidebarVisibility()
        }
        // The state for the UI tests, wherever the list's own caption is.
        .overlay(alignment: .topTrailing) {
            ShellStateReadout()
        }
        .environment(sidebarProbe)
    }

    // MARK: - Sections

    /// Projects and their sub-projects. A `TabSection` holds only tabs, so a sub-project
    /// can be a row after its parent (flat) or, with `-spike.nestedSections YES`, its parent
    /// becomes a nested section of its own.
    private var projectsSection: some TabContent<WideSidebarItem> {
        TabSection {
            ForEach(store.projects) { project in
                if config.nestedSections && !project.children.isEmpty {
                    TabSection {
                        projectTab(project, parent: nil)
                        ForEach(project.children) { child in
                            projectTab(child, parent: project)
                        }
                    } header: {
                        Text(verbatim: project.name)
                    }
                } else {
                    projectTab(project, parent: nil)
                    ForEach(project.children) { child in
                        projectTab(child, parent: project)
                    }
                }
            }
        } header: {
            Text("Projects")
        }
        .sectionActions {
            Button {
                navigation = navigation.selectingWideSidebarItem(.projects)
            } label: {
                Label { Text("All Projects") } icon: { Image(systemName: "list.bullet") }
            }
        }
        .sidebarOnly(config.sidebarOnlyMode)
    }

    private func projectTab(_ project: SpikeProject, parent: SpikeProject?) -> some TabContent<WideSidebarItem> {
        Tab(value: WideSidebarItem.project(project.id)) {
            column(.project(project.id))
        } label: {
            Label {
                // A tab's label is text and an image only (UIKit draws it): no padding
                // for a sub-project, so the nesting is in the name and VoiceOver's hint.
                Text(verbatim: parent == nil || config.nestedSections ? project.name : "› \(project.name)")
            } icon: {
                SidebarIcon.progressRing(project)
            }
        }
        .badge(store.openCount(project.id))
        .accessibilityValue(Text(verbatim: "\(Int(project.progress * 100)) percent done"))
        .accessibilityHint(parent.map { Text(verbatim: "Sub-project of \($0.name)") } ?? Text(verbatim: ""))
        .accessibilityIdentifier("wide-sidebar-project-\(project.id.rawValue)")
        // A dragged task moves to the project (issue #336). TabContent's drop has no
        // `isEnabled`: a view-only project still highlights, and the store refuses.
        .dropDestination(for: String.self) { ids in store.drop(ids, onProject: project.id) }
        .springLoadingBehavior(.enabled)
    }

    private var labelsSection: some TabContent<WideSidebarItem> {
        TabSection {
            ForEach(store.labels) { label in
                Tab(value: WideSidebarItem.label(label.id)) {
                    column(.label(label.id))
                } label: {
                    Label { Text(verbatim: label.name) } icon: { SidebarIcon.label(label) }
                }
                .badge(store.count(label.id))
                .accessibilityIdentifier("wide-sidebar-label-\(label.id.rawValue)")
            }
        } header: {
            // The app's heading shows the number of labels; a header is drawn by UIKit.
            HStack {
                Text("Labels")
                Spacer()
                Text(store.labels.count, format: .number)
            }
        }
        .sidebarOnly(config.sidebarOnlyMode)
        .collapsedUnlessSelected(isSelected: { if case .label = navigation.wideSidebarItem { true } else { false } }())
    }

    private var archivedSection: some TabContent<WideSidebarItem> {
        TabSection {
            ForEach(store.archived) { project in
                projectTab(project, parent: nil)
            }
        } header: {
            Text("Archived")
        }
        .sidebarOnly(config.sidebarOnlyMode)
        .collapsedUnlessSelected(isSelected: false)
    }

    // MARK: - Selection

    /// Whether the tab selection follows the sidebar's rows (a project is a tab of its
    /// own) or the tab bar's five tabs (a project is pushed on the Projects tab).
    ///
    /// iPadOS shows the sidebar at regular width; an iPhone only with
    /// `defaultTabBarPlacement(.sidebar)` (iOS 27). `isTabViewSidebarAvailable` and
    /// `tabBarPlacement` are only readable inside a tab's content, so the content reports
    /// them (``SidebarProbe``) and this compares the result with the size class.
    private var usesSidebar: Bool {
        guard horizontalSizeClass == .regular else { return false }
        if UIDevice.current.userInterfaceIdiom == .pad { return true }
        return config.iphoneSidebar != "off"
    }

    private var selection: Binding<WideSidebarItem> {
        Binding {
            if usesSidebar { return navigation.wideSidebarItem ?? .projects }
            return WideSidebarItem(tab: navigation.selection)
        } set: { item in
            sidebarProbe.logSelectionWrite("\(item)", sidebar: usesSidebar)
            if usesSidebar {
                navigation = navigation.selectingWideSidebarItem(item)
            } else if let tab = item.tab {
                // A tab keeps its path, as PhoneTabs does.
                navigation.selection = tab
            } else {
                navigation = navigation.selectingWideSidebarItem(item)
            }
        }
    }

    /// `conditional`: the tabs only the sidebar shows exist only while it does, so the
    /// iPhone's tab view has exactly its five tabs.
    private var includesSidebarOnlyTabs: Bool {
        config.sidebarOnlyMode != "conditional" || usesSidebar
    }

    private func column(_ item: WideSidebarItem) -> some View {
        ShellColumn(item: item, navigation: $navigation, usesSidebar: usesSidebar)
    }

    private var showsTabAccessory: Bool {
        if usesSidebar && !config.accessoryInSidebar { return false }
        // Off on a pushed task detail and Trash, as in PhoneRootView.showsAccessory.
        return !navigation.path(for: navigation.selection).contains { route in
            switch route {
            case .task: !usesSidebar
            case .trash: true
            default: false
            }
        }
    }

    private func applySidebarVisibility() {
        guard config.hideSidebarForInspector, usesSidebar else { return }
        sidebarProbe.setSidebarHidden(!visibility.isShown)
    }
}

extension WideSidebarItem {
    /// The tab bar's tab for one of the five destinations.
    init(tab: Destination) {
        switch tab {
        case .inbox: self = .inbox
        case .today: self = .today
        case .upcoming: self = .upcoming
        case .projects: self = .projects
        case .search: self = .search
        }
    }

    /// The tab bar's tab, for the items that are one.
    var tab: Destination? {
        switch self {
        case .inbox: .inbox
        case .today: .today
        case .upcoming: .upcoming
        case .projects: .projects
        case .search: .search
        default: nil
        }
    }
}

extension TabContent {
    /// A tab or section that only the sidebar shows. `placement` (the default) uses
    /// `.tabPlacement(.sidebarOnly)`, `visibility` uses `.defaultVisibility(.hidden, for: .tabBar)`;
    /// `conditional` also leaves the tab out of the tab view without the sidebar.
    @TabContentBuilder<TabValue>
    func sidebarOnly(_ mode: String) -> some TabContent<TabValue> {
        if mode == "visibility" {
            defaultVisibility(.hidden, for: .tabBar)
        } else {
            tabPlacement(.sidebarOnly)
        }
    }

    /// Labels and Archived start closed unless the selection belongs to them (the app's
    /// sidebar does this with its own disclosure state). Only a default, and only on iOS 27.
    @TabContentBuilder<TabValue>
    func collapsedUnlessSelected(isSelected: Bool) -> some TabContent<TabValue> {
        if #available(iOS 27.0, *) {
            defaultSectionExpansion(isSelected ? .expanded : .collapsed)
        } else {
            self
        }
    }
}

extension View {
    /// `.sidebarAdaptable`, or with `-spike.plainStyle YES` the automatic style that
    /// PhoneTabs uses today, to compare the iPhone's tab bar.
    @ViewBuilder
    func sidebarAdaptableUnless(_ plain: Bool) -> some View {
        if plain { self } else { tabViewStyle(.sidebarAdaptable) }
    }

    /// `defaultTabBarPlacement` (iOS 27) for an iPhone: `always` asks for the sidebar at
    /// every width, `regular` only at regular width (the open iPhone Duo), `off` leaves the
    /// iPhone's tab bar.
    @ViewBuilder
    func iphoneTabBarPlacement(_ mode: String, isRegular: Bool) -> some View {
        if #available(iOS 27.0, *) {
            switch mode {
            case "always": defaultTabBarPlacement(.sidebar)
            case "regular": defaultTabBarPlacement(isRegular ? .sidebar : .tabBar)
            default: self
            }
        } else {
            self
        }
    }
}

/// The Add Task and Undo accessory (PhoneAccessory in the app).
private struct CaptureAccessory: View {
    var body: some View {
        HStack {
            Button {} label: { Label { Text("Undo") } icon: { Image(systemName: "arrow.uturn.backward") } }
            Spacer()
            Button {} label: { Label { Text("Add Task") } icon: { Image(systemName: "plus") } }
        }
        .padding(.horizontal)
        .accessibilityIdentifier("capture-accessory")
    }
}

private struct WorkspaceSwitcherStub: View {
    var body: some View {
        Menu {
            Button { } label: { Text(verbatim: "Personal") }
            Button { } label: { Text(verbatim: "Team") }
        } label: {
            HStack {
                Circle().fill(.orange).frame(width: 10, height: 10)
                Text(verbatim: "Personal").font(.headline)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .accessibilityIdentifier("workspace-switcher")
    }
}

/// The navigation state and the tab view's writes, always on screen (top trailing, small).
private struct ShellStateReadout: View {
    @Environment(NavigationModel.self) private var model
    @Environment(SidebarProbe.self) private var probe
    @Environment(SpikeStore.self) private var store

    var body: some View {
        Text(verbatim: model.summary + "\n" + probe.summary + "\ndrop=" + store.lastDrop)
            .font(.system(size: 7).monospaced())
            .foregroundStyle(.secondary)
            .frame(maxWidth: 220, alignment: .trailing)
            .padding(.top, 2)
            .padding(.trailing, 4)
            .allowsHitTesting(false)
            .accessibilityIdentifier("shell-state")
    }
}
