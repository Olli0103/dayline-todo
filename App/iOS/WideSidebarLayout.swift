#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The shell's regular-width layout (issue #314): the iPad's layout, and the iPhone Duo's
/// when it is open. It is the system's tab view with a sidebar
/// (`.tabViewStyle(.sidebarAdaptable)`, owner decision Q6 of the design review): the
/// standard Liquid Glass sidebar, which the user shows and hides with the system's own
/// control, and which the system turns into its tab bar when it is hidden or has no room.
/// Nothing here asks for a device or a size: the shell chooses the layout by the
/// horizontal size class alone, so it is the same in a Split View or Stage Manager
/// window, in portrait and in landscape. At compact width the shell shows ``PhoneTabs``.
///
/// The sidebar has the tabs of the iPhone (Inbox, Today, Upcoming, Projects, Search) and,
/// in the sidebar only, Assigned to me while the account shares a project, a section
/// with the projects, one with the labels, one with the archived projects (issue #418),
/// then Completed and Trash; the workspace
/// switcher is the sidebar's header. Its rows are the system's: a symbol, a name and a
/// count.
///
/// No content under the sidebar (issue #382, owner decision of 2026-12-12). Each tab's
/// list is a navigation stack in the tab's content area, which the system insets by the
/// sidebar's width; no list here ignores the safe area or sets insets of its own, so rows,
/// headings, the large title and its subtitle, the bar buttons and the Add Task bar stay
/// beside the sidebar. A row that is swiped would still move under the glass, so the
/// column is also clipped at the sidebar's edge (``BesideSidebar``).
///
/// Both layouts read and write the same ``NavigationState``, so changing the width
/// (folding and unfolding, resizing the window) keeps the list, the open task, the
/// search text and the scroll positions; Quick Add's draft lives in the shell and stays
/// too. Add task and Undo sit in a glass bar in the bottom bar slot of every list of the
/// column (``WideCaptureBar``), so the last row ends above it.
struct WideSidebarLayout: View {
    let lists: TaskLists
    @Binding var navigation: NavigationState
    let account: SignedInAccount?
    /// The Add task and Undo bar, or `nil` where it would cover a task detail.
    let accessory: PhoneAccessory?
    let onShowSettings: () -> Void
    /// `false` to start with the sidebar hidden (the system's tab bar), for a snapshot.
    private let prefersSidebar: Bool

    /// The projects and labels of the sidebar.
    @State private var model: ProjectsOverviewModel

    /// Whether the sidebar is on screen, as its header reports it (`tabViewSidebarHeader`:
    /// the tab content's `tabBarPlacement` read `.bottomBar` with the sidebar open too).
    /// The tabs that are only for the sidebar (Assigned to me, the projects, labels and
    /// archived projects, Completed and Trash) are left out of the tab bar: the system
    /// still put them there despite their default visibility. The tab bar keeps the five
    /// tabs of the iPhone, from which the projects are a row away.
    @State private var showsSidebarRows: Bool

    /// - Parameter overview: A model that already observes, for a snapshot whose first
    ///   layout has every row; the layout makes its own otherwise.
    init(
        lists: TaskLists,
        navigation: Binding<NavigationState>,
        account: SignedInAccount?,
        accessory: PhoneAccessory?,
        overview: ProjectsOverviewModel? = nil,
        prefersSidebar: Bool = true,
        onShowSettings: @escaping () -> Void
    ) {
        self.lists = lists
        _navigation = navigation
        self.account = account
        self.accessory = accessory
        self.prefersSidebar = prefersSidebar
        _showsSidebarRows = State(initialValue: prefersSidebar)
        _model = State(initialValue: overview ?? lists.projectsOverviewModel())
        self.onShowSettings = onShowSettings
    }

    var body: some View {
        TabView(selection: selection) {
            listTabs
            projectTabs
            labelTabs
            archivedProjectTabs
            archiveTabs
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(SidebarPlacement(prefersSidebar: prefersSidebar))
        .tabViewSidebarHeader {
            // Switching keeps the list when it is in every workspace and opens the Inbox
            // instead of a project of the previous one, as on the Mac.
            WorkspaceSwitcher(model: lists.workspaces) {
                switch navigation.wideSidebarItem {
                case .project?, .label?: navigation = navigation.selectingWideSidebarItem(.inbox)
                default: break
                }
            }
            // The header is on screen exactly while the sidebar is: its own tabs are left out
            // of the tab bar the rest of the time (``showsSidebarRows``).
            .onAppear { showsSidebarRows = true }
            .onDisappear { showsSidebarRows = false }
        }
        .task { await model.run() }
        // The bar offers Add Task on every list of the column (``CaptureEmptyState``).
        .environment(\.showsCaptureAccessory, accessory != nil)
    }

    // MARK: - Tabs

    /// The iPhone's tabs, with Assigned to me while the account shares a project.
    @TabContentBuilder<WideSidebarItem>
    private var listTabs: some TabContent<WideSidebarItem> {
        Tab(value: WideSidebarItem.inbox) {
            column(.inbox)
        } label: {
            Label {
                Text("Inbox")
            } icon: {
                Image(systemName: "tray")
            }
        }
        .badge(lists.counts.badge(for: .inbox))
        // A task dropped here leaves its project (issue #336).
        .dropDestination(for: TaskDragItem.self) { items in
            lists.performDrop(items) { task in _ = await lists.drop(task, onProject: nil) }
        }
        .accessibilityIdentifier("wide-sidebar-inbox")
        .customizationID("dayline.inbox")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        Tab(value: WideSidebarItem.today) {
            column(.today)
        } label: {
            Label {
                Text("Today")
            } icon: {
                Image(systemName: "sun.max")
            }
        }
        .badge(lists.counts.badge(for: .today))
        .accessibilityIdentifier("wide-sidebar-today")
        .customizationID("dayline.today")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        // No count, as on the Mac: Upcoming has no end.
        Tab(value: WideSidebarItem.upcoming) {
            column(.upcoming)
        } label: {
            Label {
                Text("Upcoming")
            } icon: {
                Image(systemName: "calendar")
            }
        }
        .accessibilityIdentifier("wide-sidebar-upcoming")
        .customizationID("dayline.upcoming")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        // With a shared project, as on the Mac (issue #334). In the sidebar only: in the
        // tab bar it is a row of the Projects tab, as on the iPhone.
        Tab(value: WideSidebarItem.assigned) {
            column(.assigned)
        } label: {
            Label {
                TeamText.assignedToMe
            } icon: {
                // The user's own picture when they have one (issue #397).
                AssignedToMeIcon()
            }
        }
        .badge(lists.assigned.tasks.count)
        .hidden(!lists.team.offersAssignedToMe || leavesOut(.assigned))
        .defaultVisibility(.hidden, for: .tabBar)
        .accessibilityIdentifier("wide-sidebar-assigned")
        .customizationID("dayline.assigned")

        Tab(value: WideSidebarItem.projects) {
            column(.projects)
        } label: {
            Label {
                Text("Projects")
            } icon: {
                Image(systemName: "rectangle.stack")
            }
        }
        .accessibilityIdentifier("wide-sidebar-projects")
        .customizationID("dayline.projects")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        Tab(value: WideSidebarItem.search, role: .search) {
            column(.search)
        } label: {
            Label {
                Text("Search")
            } icon: {
                Image(systemName: "magnifyingglass")
            }
        }
        .accessibilityIdentifier("wide-sidebar-search")
        .customizationID("dayline.search")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)
    }

    /// The projects, sub-projects after theirs, each with its open count.
    @TabContentBuilder<WideSidebarItem>
    private var projectTabs: some TabContent<WideSidebarItem> {
        TabSection {
            ForEach(projectRows) { row in
                Tab(value: WideSidebarItem.project(row.id)) {
                    column(.project(row.id))
                } label: {
                    Label {
                        Text(verbatim: row.item.project.name)
                    } icon: {
                        // The project's colour where the sidebar draws a symbol's own.
                        Image(systemName: "circle.fill")
                            .foregroundStyle(UserColorStyle(row.item.project.color))
                    }
                }
                .badge(row.item.openCount)
                // Empty until the completed history is known, so VoiceOver reads no value.
                .accessibilityValue(ProjectProgressRing.accessibilityValue(row.item.progress))
                .accessibilityHint(
                    row.parentName.map { Text("Sub-project of \($0)", tableName: "Projects") } ?? Text(verbatim: ""))
                // A task dropped here moves to the project, with its subtasks (issue #336).
                .dropDestination(for: TaskDragItem.self) { items in
                    lists.performDrop(items) { task in
                        guard lists.acceptsDrop(in: row.id) else { return }
                        _ = await lists.drop(task, onProject: row.id)
                    }
                }
                .accessibilityIdentifier("wide-sidebar-project-\(row.id.rawValue)")
                .customizationID("dayline.project.\(row.id.rawValue)")
                .hidden(leavesOut(.project(row.id)))
                // Sidebar only (see ``leavesOut(_:)`` for the tab bar).
                .defaultVisibility(.hidden, for: .tabBar)
            }
        } header: {
            Text("Projects", tableName: "Projects")
        }
        .hidden(model.items.isEmpty)
        .defaultVisibility(.hidden, for: .tabBar)
    }

    @TabContentBuilder<WideSidebarItem>
    private var labelTabs: some TabContent<WideSidebarItem> {
        TabSection {
            ForEach(model.labels) { label in
                Tab(value: WideSidebarItem.label(label.id)) {
                    column(.label(label.id))
                } label: {
                    Label {
                        Text(verbatim: label.name)
                    } icon: {
                        Image(systemName: "tag.fill")
                            .foregroundStyle(UserColorStyle(label.color))
                    }
                }
                .badge(model.labelCount(for: label.id) ?? 0)
                .accessibilityIdentifier("wide-sidebar-label-\(label.id.rawValue)")
                .customizationID("dayline.label.\(label.id.rawValue)")
                .hidden(leavesOut(.label(label.id)))
                .defaultVisibility(.hidden, for: .tabBar)
            }
        } header: {
            Text("Labels", tableName: "Projects")
        }
        .hidden(model.labels.isEmpty)
        .defaultVisibility(.hidden, for: .tabBar)
    }

    /// Archived projects (issue #418): a section of its own below the projects and labels.
    /// A row opens the project read-only; a task can't be dropped on it
    /// (``TaskLists/acceptsDrop(in:)``), so it is no drop destination.
    @TabContentBuilder<WideSidebarItem>
    private var archivedProjectTabs: some TabContent<WideSidebarItem> {
        TabSection {
            ForEach(model.archivedItems) { item in
                Tab(value: WideSidebarItem.project(item.id)) {
                    column(.project(item.id))
                } label: {
                    Label {
                        Text(verbatim: item.project.name)
                    } icon: {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(UserColorStyle(item.project.color))
                    }
                }
                .badge(item.openCount)
                // Empty until the completed history is known, so VoiceOver reads no value.
                .accessibilityValue(ProjectProgressRing.accessibilityValue(item.progress))
                .accessibilityIdentifier("wide-sidebar-project-\(item.id.rawValue)")
                .customizationID("dayline.archived.\(item.id.rawValue)")
                .hidden(leavesOut(.project(item.id)))
                .defaultVisibility(.hidden, for: .tabBar)
            }
        } header: {
            Text("Archived", tableName: "Projects")
        }
        .hidden(model.archivedItems.isEmpty)
        .defaultVisibility(.hidden, for: .tabBar)
    }

    /// Completed and Trash; no counts, like Upcoming: the lists have no end.
    @TabContentBuilder<WideSidebarItem>
    private var archiveTabs: some TabContent<WideSidebarItem> {
        TabSection {
            Tab(value: WideSidebarItem.completed) {
                column(.completed)
            } label: {
                Label {
                    CompletedText.title
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
            }
            .accessibilityIdentifier("wide-sidebar-completed")
            .customizationID("dayline.completed")
            .hidden(leavesOut(.completed))
            .defaultVisibility(.hidden, for: .tabBar)

            Tab(value: WideSidebarItem.trash) {
                column(.trash)
            } label: {
                Label {
                    Text("Trash", tableName: "Trash")
                } icon: {
                    Image(systemName: "trash")
                }
            }
            .accessibilityIdentifier("wide-sidebar-trash")
            .customizationID("dayline.trash")
            .hidden(leavesOut(.trash))
            .defaultVisibility(.hidden, for: .tabBar)
        }
        .defaultVisibility(.hidden, for: .tabBar)
    }

    /// A project of the sidebar; `parentName` for a sub-project.
    private struct ProjectRow: Identifiable, Sendable {
        let item: ProjectListItem
        let parentName: String?
        var id: ProjectID { item.id }
    }

    private var projectRows: [ProjectRow] {
        model.items.flatMap { item in
            [ProjectRow(item: item, parentName: nil)]
                + item.children.map { ProjectRow(item: $0, parentName: item.project.name) }
        }
    }

    // MARK: - The list column

    /// A tab's list in its own navigation stack, as a tab's stack on the iPhone: the
    /// large title scrolls with the list and collapses into the bar.
    private func column(_ item: WideSidebarItem) -> some View {
        let bar = WideCaptureBar(accessory: accessory)
        return NavigationStack(path: path(item)) {
            root(item)
                .toolbar {
                    AccountToolbarItem(account: account, hasSyncProblem: lists.status.banner != nil) {
                        onShowSettings()
                    }
                }
                .parentCompletionOffer(lists.parentOffer)
                .wideCaptureBar(bar)
                .phoneListRoutes(lists: lists, anchor: anchor, captureBar: bar)
        }
        .taskRowActionsHost(lists: lists)
        // Rows that scroll under the title are covered, not only softened: they stayed
        // readable behind "Today" and its date (issue #382).
        .scrollEdgeEffectStyle(.hard, for: .top)
        .modifier(BesideSidebar())
    }

    /// The list of a tab.
    @ViewBuilder
    private func root(_ item: WideSidebarItem) -> some View {
        switch item {
        case .inbox:
            InboxScreen(lists: lists, scrollAnchor: anchor(.inbox))
        case .today:
            TodayScreen(lists: lists, scrollAnchor: anchor(.today))
        case .upcoming:
            UpcomingScreen(lists: lists, scrollAnchor: anchor(.upcoming))
        case .assigned:
            AssignedScreen(lists: lists, scrollAnchor: anchor(.assigned))
        case .search:
            SearchScreen(lists: lists, query: searchQuery)
        case let .project(id):
            ProjectScreen(lists: lists, projectID: id, scrollAnchor: anchor(.project(id)))
        case let .label(id):
            LabelScreen(lists: lists, labelID: id, scrollAnchor: anchor(.label(id)))
        case .completed:
            CompletedScreen(lists: lists, scrollAnchor: anchor(.completed))
        case .trash:
            TrashScreen(lists: lists)
        case .projects:
            ProjectsScreen(lists: lists, scrollAnchor: anchor(.projects))
        }
    }

    /// The tab that shows the current list; Projects while its own list is open.
    private var shownItem: WideSidebarItem { navigation.wideSidebarItem ?? .projects }

    /// Whether the sidebar-only tab `item` is left out of the tab view: only while the tab
    /// bar is shown at the bottom, and never the chosen tab, which the tab view must keep
    /// (selecting a tab it no longer has stops the app).
    private func leavesOut(_ item: WideSidebarItem) -> Bool {
        !showsSidebarRows && item != shownItem
    }

    private var selection: Binding<WideSidebarItem> {
        Binding {
            shownItem
        } set: { item in
            navigation = navigation.selectingWideSidebarItem(item)
        }
    }

    /// What `item`'s stack has pushed. Only the shown tab has a path: the navigation
    /// state keeps one per iPhone tab, and a project, a label, Completed, Assigned to me
    /// and Trash share the Projects tab's.
    private func path(_ item: WideSidebarItem) -> Binding<[ListRoute]> {
        Binding {
            shownItem == item ? navigation.wideColumnPath : []
        } set: { path in
            guard shownItem == item else { return }
            navigation.setWideColumnPath(path)
        }
    }

    private func anchor(_ list: ListKey) -> Binding<String?> {
        Binding {
            navigation.scrollAnchor(for: list)
        } set: { anchor in
            navigation.setScrollAnchor(anchor, for: list)
        }
    }

    private var searchQuery: Binding<String> {
        Binding {
            lists.search.query
        } set: { query in
            lists.search.query = query
            navigation.searchQuery = query
        }
    }
}

/// Starts the tab view with its sidebar shown (or, for a snapshot, hidden). On the iPad
/// the user changes it with the system's control; on an iPhone the system shows one of
/// the two (`defaultTabBarPlacement`, iOS 27).
private struct SidebarPlacement: ViewModifier {
    let prefersSidebar: Bool

    func body(content: Content) -> some View {
        let placement: AdaptableTabBarPlacement = prefersSidebar ? .sidebar : .tabBar
        if #available(iOS 27.0, *) {
            content
                .defaultAdaptableTabBarPlacement(placement)
                .defaultTabBarPlacement(placement)
        } else {
            content
                .defaultAdaptableTabBarPlacement(placement)
        }
    }
}

/// Keeps a list column beside the sidebar (issue #382): what the column draws before its
/// leading safe area edge, where the system's sidebar floats, is clipped. The system
/// already insets the rows, titles and bars by the sidebar's width; without the clip a
/// swiped row, and the list's own background, would still show through the sidebar's
/// glass. The top, the bottom and the trailing edge are not clipped, so the bars keep
/// their place and the list scrolls under them as everywhere.
private struct BesideSidebar: ViewModifier {
    func body(content: Content) -> some View {
        Color.clear
            .ignoresSafeArea(.all, edges: [.top, .bottom, .trailing])
            .overlay { content }
            .clipped()
    }
}

/// The Add Task and Undo bar of the regular-width layout's list column (issue #382).
///
/// It sits in the bottom bar slot (`safeAreaBar`) of each list of the column, the root
/// and the pushed ones, like the selection toolbar and "Complete the parent too?": the
/// list's content ends above it, so the last row scrolls clear of the bar, and rows that
/// scroll under it get the scroll edge effect instead of showing through the glass. The
/// bar is one Liquid Glass capsule.
struct WideCaptureBar {
    /// The bar's content, or `nil` where the bar is off (a task detail, Trash).
    let accessory: PhoneAccessory?
}

extension View {
    /// The wide layout's Add Task and Undo bar below this list; nothing with `nil` (the
    /// tab bar's layout, whose accessory sits on the tab bar).
    @ViewBuilder
    func wideCaptureBar(_ bar: WideCaptureBar?) -> some View {
        if let bar {
            safeAreaBar(edge: .bottom) {
                if let accessory = bar.accessory {
                    accessory
                        .frame(maxWidth: 520, minHeight: 48)
                        // Opaque with Reduce Transparency, outlined with Increase Contrast (#413).
                        .controlSurface(in: .capsule, isInteractive: true)
                        .padding(.horizontal, Spacing.l)
                        .padding(.vertical, Spacing.s)
                }
            }
        } else {
            self
        }
    }
}
#endif
