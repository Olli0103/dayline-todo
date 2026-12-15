#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A dedicated column keeps sidebar text off the task list, even in portrait.
/// The five tabs and the sidebar share NavigationState across resizing and folding.
struct WideSidebarLayout: View {
    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.clear
    let lists: TaskLists
    @Binding var navigation: NavigationState
    let account: SignedInAccount?
    /// The Add task and Undo bar, or `nil` where it would cover a task detail.
    let accessory: PhoneAccessory?
    let onOpenTask: @MainActor (TaskID) -> Void
    let onShowSettings: () -> Void
    @Environment(\.accentColorChoice) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model: ProjectsOverviewModel
    @State private var showsSidebarRows: Bool
    @State private var showsHelp = false
    @State private var projectsOpen = true
    @State private var labelsOpen = false
    @State private var archiveOpen = false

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
        if case .label? = navigation.wrappedValue.wideSidebarItem { _labelsOpen = State(initialValue: true) }
        _showsSidebarRows = State(initialValue: prefersSidebar)
        _model = State(initialValue: overview ?? lists.projectsOverviewModel())
        self.onOpenTask = onOpenTask
        self.onShowSettings = onShowSettings
    }

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if showsSidebarRows {
                    sidebar(short: proxy.size.height < 680)
                        .frame(width: min(proxy.size.width * 0.43, typeSize.isAccessibilitySize ? 384 : 288))
                    Divider()
                }
                TabView(selection: $navigation.selection) {
                    listTabs
                }
                .tabViewStyle(.tabBarOnly)
            }
        }
        .onChange(of: model.archivedItems, initial: true) {
            if case let .project(id) = shownItem, model.archivedItems.contains(where: { $0.id == id }) {
                archiveOpen = true
            }
        }
        .sheet(isPresented: $showsHelp) {
            SidebarHelpSheet()
        }
        .task { await model.run() }
        // The bar offers Add Task on every list of the column (``CaptureEmptyState``).
        .environment(\.showsCaptureAccessory, accessory != nil)
    }

    private func sidebar(short: Bool) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if lists.workspaces.isVisible {
                        WorkspaceSwitcher(model: lists.workspaces) {
                            switch navigation.wideSidebarItem {
                            case .project?, .label?: navigation = navigation.selectingWideSidebarItem(.inbox)
                            default: break
                            }
                        }
                        .padding(12)
                    }
                    destinations(short: short)
                    groups
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }
            .clipped()
            Divider()
            Group {
                if short || typeSize.isAccessibilitySize { footerIcons } else { footer }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, short ? 0 : 6)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    @ViewBuilder private func destinations(short: Bool) -> some View {
        row(.inbox, "inbox", Text("Inbox"), .inbox, lists.counts.badge(for: .inbox))
            .dropDestination(for: TaskDragItem.self) { (items: [TaskDragItem], _: DropSession) in
                lists.performDrop(items) { task in _ = await lists.drop(task, onProject: nil) }
            }
        row(.today, "today", Text("Today"), .today, lists.counts.badge(for: .today))
        row(.upcoming, "upcoming", Text("Upcoming"), .upcoming)
        if lists.team.offersAssignedToMe {
            link(.assigned, "assigned", TeamText.assignedToMe, lists.assigned.tasks.count) { AssignedToMeIcon() }
        }
        row(.filters, "filters", FiltersText.title, .filters)
        row(.reporting, "reporting", ReportingText.title, .reporting)
        if !short && !typeSize.isAccessibilitySize {
            link(.search, "search", Text("Search")) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
        }
    }

    private var groups: some View {
        VStack(spacing: 0) {
            Divider().padding(.top, 4)
            HStack(spacing: 0) {
                row(.projects, "projects", Text("Projects"), .projects)
                if !model.items.isEmpty {
                    Button {
                        projectsOpen.toggle()
                    } label: {
                        Image(systemName: projectsOpen ? "chevron.down" : "chevron.forward")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Projects", tableName: "Projects"))
                    .accessibilityValue(Text(projectsOpen ? "Expanded" : "Collapsed", tableName: "QuickAdd"))
                    .accessibilityIdentifier("wide-group-projects")
                }
            }
            if projectsOpen {
                ForEach(projectRows) { row in
                    projectLink(row.item)
                        .padding(.leading, row.parentName == nil ? 12 : 26)
                        .accessibilityHint(
                            row.parentName.map { Text("Sub-project of \($0)", tableName: "Projects") }
                                ?? Text(verbatim: "")
                        )
                        .dropDestination(for: TaskDragItem.self) { (items: [TaskDragItem], _: DropSession) in
                            lists.performDrop(items) { task in
                                guard lists.acceptsDrop(in: row.id) else { return }
                                _ = await lists.drop(task, onProject: row.id)
                            }
                        }
                }
            }
            heading(Text("Labels", tableName: "Projects"), "labels", model.labels.count, $labelsOpen)
            if labelsOpen {
                ForEach(model.labels) { label in
                    link(
                        .label(label.id), "label-\(label.id.rawValue)", Text(verbatim: label.name),
                        model.labelCount(for: label.id) ?? 0
                    ) {
                        SidebarLabelIcon(color: label.color)
                    }
                }
            }
            heading(Text("Archived", tableName: "Projects"), "archived", model.archivedItems.count, $archiveOpen)
            if archiveOpen {
                ForEach(model.archivedItems) { item in projectLink(item) }
            }
        }
    }

    private func projectLink(_ item: ProjectListItem) -> some View {
        link(.project(item.id), "project-\(item.id.rawValue)", Text(verbatim: item.project.name), item.openCount) {
            ProjectProgressRing(color: item.project.color, progress: item.progress)
        }
        .accessibilityValue(ProjectProgressRing.accessibilityValue(item.progress))
    }

    private func heading(_ title: Text, _ id: String, _ count: Int, _ open: Binding<Bool>) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                open.wrappedValue.toggle()
            } label: {
                HStack(spacing: 8) {
                    title.font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(count, format: .number).monospacedDigit()
                    if count > 0 {
                        Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.forward")
                            .accessibilityHidden(true)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("wide-group-\(id)")
            .accessibilityValue(Text(open.wrappedValue && count > 0 ? "Expanded" : "Collapsed", tableName: "QuickAdd"))
        }
        .padding(.top, 2)
    }

    private var footer: some View {
        VStack(spacing: 2) {
            row(.completed, "completed", CompletedText.title, .completed)
            row(.trash, "trash", Text("Trash", tableName: "Trash"), .trash)
            Button {
                showsHelp = true
            } label: {
                line(Text("Help", tableName: "Help"), 0) { SidebarGlyph(icon: .help, style: sidebarStyle) }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar-help")
        }
    }

    private var footerIcons: some View {
        HStack {
            Button {
                navigation = navigation.selectingWideSidebarItem(.search)
            } label: {
                Image(systemName: "magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        shownItem == .search ? accent.dynamicColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 12)
                    )
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Search"))
            .accessibilityIdentifier("wide-sidebar-search")
            .accessibilityAddTraits(shownItem == .search ? .isSelected : [])
            footerButton(.completed, "wide-sidebar-completed", CompletedText.title, .completed)
            footerButton(.trash, "wide-sidebar-trash", Text("Trash", tableName: "Trash"), .trash)
            footerButton(nil, "sidebar-help", Text("Help", tableName: "Help"), .help)
        }
    }

    private func footerButton(_ item: WideSidebarItem?, _ id: String, _ title: Text, _ icon: SidebarIcon) -> some View {
        Button {
            if let item { navigation = navigation.selectingWideSidebarItem(item) } else { showsHelp = true }
        } label: {
            SidebarGlyph(icon: icon, style: sidebarStyle)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(shownItem == item ? accent.dynamicColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(shownItem == item ? .isSelected : [])
    }

    private func row(_ item: WideSidebarItem, _ id: String, _ title: Text, _ icon: SidebarIcon, _ count: Int = 0)
        -> some View
    {
        link(item, id, title, count) { SidebarGlyph(icon: icon, style: sidebarStyle) }
    }

    private func link<Icon: View>(
        _ item: WideSidebarItem, _ id: String, _ title: Text, _ count: Int = 0, @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button {
            navigation = navigation.selectingWideSidebarItem(item)
        } label: {
            line(title, count, icon: icon)
                .fontWeight(item == shownItem ? .semibold : .regular)
                .background(item == shownItem ? accent.dynamicColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(item == shownItem ? .isSelected : [])
        .accessibilityIdentifier("wide-sidebar-\(id)")
    }

    private func line<Icon: View>(_ title: Text, _ count: Int, @ViewBuilder icon: () -> Icon) -> some View {
        let badge = Text(count, format: .number).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        icon()
                        Spacer()
                        if count > 0 { badge }
                    }
                    title.fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 10) {
                    icon().frame(width: 26)
                    title.lineLimit(1)
                    Spacer(minLength: 0)
                    if count > 0 { badge.fixedSize() }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 6)
        .frame(maxWidth: .infinity, minHeight: sidebarStyle == .compact ? 44 : 46, alignment: .leading)
        .contentShape(Rectangle())
    }

    @TabContentBuilder<Destination>
    private var listTabs: some TabContent<Destination> {
        Tab(value: Destination.inbox) {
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
        .customizationID("dayline.inbox")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        Tab(value: Destination.today) {
            column(.today)
        } label: {
            Label {
                Text("Today")
            } icon: {
                SidebarGlyph(icon: .today, style: sidebarStyle)
            }
        }
        .badge(lists.counts.badge(for: .today))
        .customizationID("dayline.today")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        // No count, as on the Mac: Upcoming has no end.
        Tab(value: Destination.upcoming) {
            column(.upcoming)
        } label: {
            Label {
                Text("Upcoming")
            } icon: {
                SidebarGlyph(icon: .upcoming, style: sidebarStyle)
            }
        }
        .customizationID("dayline.upcoming")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        Tab(value: Destination.projects) {
            let item: WideSidebarItem = navigation.selection == .projects ? shownItem : .projects
            column(item).id(item)
        } label: {
            Label {
                Text("Projects")
            } icon: {
                SidebarGlyph(icon: .projects, style: sidebarStyle)
            }
        }
        .customizationID("dayline.projects")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)

        Tab(value: Destination.search, role: .search) {
            column(.search)
        } label: {
            Label {
                Text("Search")
            } icon: {
                Image(systemName: "magnifyingglass")
            }
        }
        .customizationID("dayline.search")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)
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

    /// Each tab keeps its stack. An inline title leaves the full column for tasks.
    private func column(_ item: WideSidebarItem) -> some View {
        let bar = WideCaptureBar(accessory: accessory)
        return NavigationStack(path: path(item)) {
            root(item)
                .navigationBarTitleDisplayMode(showsSidebarRows ? .inline : .automatic)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showsSidebarRows.toggle()
                        } label: {
                            Image(systemName: "sidebar.leading")
                        }
                        .accessibilityLabel(
                            Text(showsSidebarRows ? "Hide Sidebar" : "Show Sidebar", tableName: "Settings")
                        )
                        .accessibilityIdentifier("wide-sidebar-toggle")
                    }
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
        .toolbarVisibility(showsSidebarRows ? .hidden : .visible, for: .tabBar)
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
    private var shownItem: WideSidebarItem {
        if !showsSidebarRows && navigation.selection == .projects { return .projects }
        return navigation.wideSidebarItem ?? .projects
    }

    /// What `item`'s stack has pushed. Only the shown tab has a path: the navigation
    /// state keeps one per iPhone tab, and a project, a label, Completed, Assigned to me
    /// and Trash share the Projects tab's.
    private func path(_ item: WideSidebarItem) -> Binding<[ListRoute]> {
        Binding {
            guard shownItem == item else { return [] }
            // With no sidebar, keep the full Projects path so Back can reach its root.
            return showsSidebarRows ? navigation.wideColumnPath : navigation.path(for: navigation.selection)
        } set: { path in
            guard shownItem == item else { return }
            if showsSidebarRows {
                navigation.setWideColumnPath(path)
            } else {
                navigation.setPath(path, for: navigation.selection)
            }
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
