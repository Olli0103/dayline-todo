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
/// count. The sidebar-only rows carry `.tabPlacement(.sidebarOnly)`, but on an iPhone the
/// system's tab bar shows them all the same (iOS 27.0, snapshot "Regular width: Today with
/// the sidebar hidden": a tab per project and "More" instead of Search). So while the
/// sidebar is hidden they are left out of the tab view (``leavesOut(_:)``), and the tab
/// bar has the five tabs of the iPhone. Whether the sidebar is on screen is what its
/// bottom bar reports (``SidebarPresence``): the bottom bar stays in place while the
/// sidebar's rows scroll. The header, which reported it before, scrolls away with the
/// rows, and every row of a project or label then left the sidebar while it scrolled
/// (owner video of 2026-12-13).
///
/// No content under the sidebar (issue #382, owner decision of 2026-12-12). Each tab's
/// list is a navigation stack in the tab's content area, which the system insets by the
/// sidebar's width. On the open Duo (iOS 27.2) plain lists can lose the remaining
/// margin between that edge and their content. Give those lists the title's 20 pt
/// margin while the sidebar is visible. Leave grouped lists and the bars to the system.
/// The list background still extends under the floating sidebar during a swipe.
///
/// Both layouts read and write the same ``NavigationState``, so changing the width
/// (folding and unfolding, resizing the window) keeps the list, the open task, the
/// search text and the scroll positions; Quick Add's draft lives in the shell and stays
/// too. Add task and Undo sit in a glass bar in the bottom bar slot of every list of the
/// column (``WideCaptureBar``), so the last row ends above it.
struct WideSidebarLayout: View {
    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.clear
    let lists: TaskLists
    @Binding var navigation: NavigationState
    let account: SignedInAccount?
    /// The Add task and Undo bar, or `nil` where it would cover a task detail.
    let accessory: PhoneAccessory?
    let onOpenTask: @MainActor (TaskID) -> Void
    let onShowSettings: () -> Void
    /// `false` to start with the sidebar hidden (the system's tab bar), for a snapshot.
    private let prefersSidebar: Bool

    /// The projects and labels of the sidebar.
    @State private var model: ProjectsOverviewModel

    /// Whether the sidebar is on screen, as its bottom bar reports it (``SidebarPresence``;
    /// the tab content's `tabBarPlacement` read `.bottomBar` with the sidebar open too).
    /// The tabs that are only for the sidebar (Assigned to me, the projects, labels and
    /// archived projects, Completed and Trash) are left out of the tab bar.
    @State private var showsSidebarRows: Bool
    @State private var showsHelp = false

    /// - Parameter overview: A model that already observes, for a snapshot whose first
    ///   layout has every row; the layout makes its own otherwise.
    init(
        lists: TaskLists,
        navigation: Binding<NavigationState>,
        account: SignedInAccount?,
        accessory: PhoneAccessory?,
        overview: ProjectsOverviewModel? = nil,
        prefersSidebar: Bool = true,
        onOpenTask: @escaping @MainActor (TaskID) -> Void,
        onShowSettings: @escaping () -> Void
    ) {
        self.lists = lists
        _navigation = navigation
        self.account = account
        self.accessory = accessory
        self.prefersSidebar = prefersSidebar
        _showsSidebarRows = State(initialValue: prefersSidebar)
        _model = State(initialValue: overview ?? lists.projectsOverviewModel())
        self.onOpenTask = onOpenTask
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
        }
        .tabViewSidebarBottomBar {
            Button {
                showsHelp = true
            } label: {
                Label {
                    Text("Help", tableName: "Help")
                } icon: {
                    SidebarGlyph(icon: .help, style: sidebarStyle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .accessibilityIdentifier("sidebar-help")
            .background { SidebarPresence(isShown: $showsSidebarRows) }
        }
        .sheet(isPresented: $showsHelp) {
            SidebarHelpSheet()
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
                SidebarGlyph(icon: .inbox, style: sidebarStyle)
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
                SidebarGlyph(icon: .today, style: sidebarStyle)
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
                SidebarGlyph(icon: .upcoming, style: sidebarStyle)
            }
        }
        .accessibilityIdentifier("wide-sidebar-upcoming")
        .customizationID("dayline.upcoming")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        Tab(value: WideSidebarItem.filters) {
            column(.filters)
        } label: {
            Label { FiltersText.title } icon: { SidebarGlyph(icon: .filters, style: sidebarStyle) }
        }
        .hidden(leavesOut(.filters))
        .tabPlacement(.sidebarOnly)
        .accessibilityIdentifier("wide-sidebar-filters")
        .customizationID("dayline.filters")

        Tab(value: WideSidebarItem.reporting) {
            column(.reporting)
        } label: {
            Label { ReportingText.title } icon: { SidebarGlyph(icon: .reporting, style: sidebarStyle) }
        }
        .hidden(leavesOut(.reporting))
        .tabPlacement(.sidebarOnly)
        .accessibilityIdentifier("wide-sidebar-reporting")
        .customizationID("dayline.reporting")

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
        .tabPlacement(.sidebarOnly)
        .accessibilityIdentifier("wide-sidebar-assigned")
        .customizationID("dayline.assigned")

        Tab(value: WideSidebarItem.projects) {
            column(.projects)
        } label: {
            Label {
                Text("Projects")
            } icon: {
                SidebarGlyph(icon: .projects, style: sidebarStyle)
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
                        // The project's progress ring in its colour, as in the Projects list.
                        SidebarProjectIcon(color: row.item.project.color, progress: row.item.progress)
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
                .tabPlacement(.sidebarOnly)
            }
        } header: {
            Text("Projects", tableName: "Projects")
        }
        .hidden(model.items.isEmpty)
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
                        // In the label's colour, not the sidebar's tint.
                        SidebarLabelIcon(color: label.color)
                    }
                }
                .badge(model.labelCount(for: label.id) ?? 0)
                .accessibilityIdentifier("wide-sidebar-label-\(label.id.rawValue)")
                .customizationID("dayline.label.\(label.id.rawValue)")
                .hidden(leavesOut(.label(label.id)))
                .tabPlacement(.sidebarOnly)
            }
        } header: {
            Text("Labels", tableName: "Projects")
        }
        .hidden(model.labels.isEmpty)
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
                        SidebarProjectIcon(color: item.project.color, progress: item.progress)
                    }
                }
                .badge(item.openCount)
                // Empty until the completed history is known, so VoiceOver reads no value.
                .accessibilityValue(ProjectProgressRing.accessibilityValue(item.progress))
                .accessibilityIdentifier("wide-sidebar-project-\(item.id.rawValue)")
                .customizationID("dayline.archived.\(item.id.rawValue)")
                .hidden(leavesOut(.project(item.id)))
                .tabPlacement(.sidebarOnly)
            }
        } header: {
            Text("Archived", tableName: "Projects")
        }
        .hidden(model.archivedItems.isEmpty)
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
                    SidebarGlyph(icon: .completed, style: sidebarStyle)
                }
            }
            .accessibilityIdentifier("wide-sidebar-completed")
            .customizationID("dayline.completed")
            .hidden(leavesOut(.completed))
            .tabPlacement(.sidebarOnly)

            Tab(value: WideSidebarItem.trash) {
                column(.trash)
            } label: {
                Label {
                    Text("Trash", tableName: "Trash")
                } icon: {
                    SidebarGlyph(icon: .trash, style: sidebarStyle)
                }
            }
            .accessibilityIdentifier("wide-sidebar-trash")
            .customizationID("dayline.trash")
            .hidden(leavesOut(.trash))
            .tabPlacement(.sidebarOnly)
        }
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
                    ToolbarItem(placement: .topBarLeading) {
                        NotificationBell(lists: lists, onOpen: onOpenTask)
                    }
                    AccountToolbarItem(account: account, hasSyncProblem: lists.status.banner != nil) {
                        onShowSettings()
                    }
                }
                .parentCompletionOffer(lists.parentOffer)
                .wideCaptureBar(bar)
                .phoneListRoutes(lists: lists, onOpenTask: onOpenTask, anchor: anchor, captureBar: bar)
        }
        .environment(\.taskListLeadingMargin, showsSidebarRows ? 20 : nil)
        .taskRowActionsHost(lists: lists)
        // Rows that scroll under the title or the Add Task bar are covered, not only
        // softened: they stayed readable behind "Today" and its date (issue #382) and
        // through the bar (owner, 2026-12-13).
        .scrollEdgeEffectStyle(.hard, for: [.top, .bottom])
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
        case .reporting:
            ReportingView(lists: lists, onOpen: onOpenTask).id(lists.owner)
        case .filters:
            FiltersAndLabelsView(lists: lists, onOpen: onOpenTask)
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
    /// bar is shown instead of the sidebar, and never the chosen tab, which the tab view
    /// must keep (selecting a tab it no longer has stops the app).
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

/// Reports whether the sidebar is on screen (``WideSidebarLayout/showsSidebarRows``). It
/// is the sidebar's bottom bar, which the system keeps in place below the rows however far
/// they are scrolled, so it appears and disappears with the sidebar and with nothing
/// else. It draws nothing and has no height.
private struct SidebarPresence: View {
    @Binding var isShown: Bool

    var body: some View {
        Color.clear
            .frame(height: 0)
            .accessibilityHidden(true)
            .onAppear { isShown = true }
            .onDisappear { isShown = false }
    }
}

/// A project's icon in the sidebar: its progress ring in the project's colour
/// (``ProjectProgressRing``), as in the Projects list (owner, 2026-12-13). The sidebar
/// draws a row's symbol in the tint, so a symbol coloured by `foregroundStyle` came out
/// in the accent for every project; the ring is drawn into an image kept in its own
/// colours (`renderingMode(.original)`). VoiceOver reads the progress as the row's value.
///
/// The image is as wide as the place the sidebar keeps for a symbol
/// (``SidebarIconImages/slotWidth``), the ring in its middle: the sidebar gives an image
/// that is no symbol its own width, and a narrower one moved the project's name to the
/// left of "Inbox" and "Today". Like the sidebar's symbols, it keeps its size at the
/// accessibility text sizes. Images are drawn once per colour, progress and appearance
/// (``SidebarIconImages``), not on every update of the sidebar.
private struct SidebarProjectIcon: View {
    let color: String?
    let progress: Double?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let image = SidebarIconImages.ring(
            color: color, progress: progress, colorScheme: colorScheme, contrast: contrast, scale: displayScale)
        {
            Image(uiImage: image)
                .renderingMode(.original)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "circle.dotted")
        }
    }
}

/// A label's icon in the sidebar: the tag symbol in the label's colour. The symbol is
/// coloured as an image (`alwaysOriginal`), which the sidebar shows as it is instead of
/// in its tint; it stays a symbol, so the sidebar sizes and places it like every other
/// row's. A label without a colour of its own has the secondary label colour.
private struct SidebarLabelIcon: View {
    let color: String?

    var body: some View {
        if let symbol = UIImage(systemName: "tag.fill") {
            Image(uiImage: symbol.withTintColor(tint, renderingMode: .alwaysOriginal))
                .accessibilityHidden(true)
        } else {
            Image(systemName: "tag.fill")
        }
    }

    private var tint: UIColor {
        guard let parsed = UserColor.parse(color) else { return .secondaryLabel }
        return UIColor(red: parsed.red, green: parsed.green, blue: parsed.blue, alpha: 1)
    }
}

/// The images of the sidebar's project icons, kept by what they show.
@MainActor
private enum SidebarIconImages {
    /// The width the sidebar keeps for a row's symbol at the standard text size, measured
    /// on the snapshot "Regular width: Today with its overdue tasks, the sidebar shown"
    /// (iOS 27.0): symbols are centred 14 pt after the row's leading edge and the names
    /// start 10.5 pt after that place's end.
    static let slotWidth: CGFloat = 28
    /// The image's height: the ring (16 pt) with room for its round line caps.
    static let slotHeight: CGFloat = 22

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 256
        return cache
    }()

    /// The progress ring of a project, `progress` to the nearest percent.
    static func ring(
        color: String?, progress: Double?, colorScheme: ColorScheme, contrast: ColorSchemeContrast, scale: CGFloat
    ) -> UIImage? {
        let percent = progress.map { Int(($0 * 100).rounded()) }
        let appearance = "\(colorScheme == .dark ? "dark" : "light")|\(contrast == .increased ? "high" : "standard")"
        let key = "\(color ?? "-")|\(percent.map(String.init) ?? "-")|\(appearance)|\(scale)" as NSString
        if let image = cache.object(forKey: key) { return image }
        let renderer = ImageRenderer(
            content: ProjectProgressRing(color: color, progress: percent.map { Double($0) / 100 })
                .frame(width: slotWidth, height: slotHeight)
                // The renderer starts from the default environment: what the ring reads
                // is passed on, and its size stays the standard one, like the symbols'.
                .environment(\.colorScheme, colorScheme)
                .environment(\._colorSchemeContrast, contrast)
                .environment(\.dynamicTypeSize, .large))
        renderer.scale = scale
        guard let image = renderer.uiImage else { return nil }
        cache.setObject(image, forKey: key)
        return image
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
