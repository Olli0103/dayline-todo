#if os(iOS)
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

// The iPhone lists of docs/ux-concept.md §2: plain lists on the system background,
// title-case headings, no chevrons on task rows, one account button per root screen.

/// A task row in an iPhone list: opens the detail on tap (no chevron: rows are not
/// navigation items), completes on a leading full swipe, schedules on a trailing
/// swipe, and has the same actions in its context menu.
struct PhoneTaskRow: View {
    let task: TaskItem
    let store: LabStore
    var context = RowContext.everywhere
    let actions: PhoneActions

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationLink(value: PhoneRoute.task(task.id)) { EmptyView() }
                .opacity(0)
                .accessibilityHidden(true)
            LabTaskRow(task: task, store: store, context: context)
        }
        .listRowInsets(EdgeInsets(top: Spacing.tight, leading: Spacing.small, bottom: Spacing.tight, trailing: Spacing.regular))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                withAnimation(.snappy) { store.toggleCompletion(task.id) }
            } label: {
                Label { Text(lab: "Complete") } icon: { Image(systemName: "checkmark") }
            }
            .tint(.iris)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                actions.schedule(task.id)
            } label: {
                Label { Text(lab: "Schedule") } icon: { Image(systemName: "calendar") }
            }
            .tint(.orange)
            Button {
                actions.schedule(task.id)
            } label: {
                Label { Text(lab: "Move") } icon: { Image(systemName: "arrow.right.square") }
            }
            .tint(.indigo)
        }
        .contextMenu {
            TaskMenu(task: task, store: store, actions: actions)
        }
    }
}

/// Row actions in the order of the swipe actions, then the rest.
struct TaskMenu: View {
    let task: TaskItem
    let store: LabStore
    let actions: PhoneActions

    var body: some View {
        Button {
            store.toggleCompletion(task.id)
        } label: {
            Label { Text(lab: "Complete") } icon: { Image(systemName: "checkmark.circle") }
        }
        Menu {
            QuickWhenButtons(store: store, taskID: task.id)
            Button {
                actions.schedule(task.id)
            } label: {
                Label { Text(lab: "Pick date…") } icon: { Image(systemName: "calendar") }
            }
        } label: {
            Label { Text(lab: "Schedule") } icon: { Image(systemName: "calendar") }
        }
        Menu {
            ForEach(store.projectTree) { entry in
                Button {} label: { Text(verbatim: entry.project.name) }
            }
        } label: {
            Label { Text(lab: "Move to project") } icon: { Image(systemName: "arrow.right.square") }
        }
        Menu {
            PriorityButtons(store: store, taskID: task.id)
        } label: {
            Label { Text(lab: "Priority") } icon: { Image(systemName: "flag") }
        }
    }
}

/// Today, This Evening, Tomorrow, Next Week, No Date: the quick choices of the When
/// picker, also used in menus.
struct QuickWhenButtons: View {
    let store: LabStore
    let taskID: TaskID

    var body: some View {
        let today = store.today
        Button {
            store.setDue(.allDay(today), for: taskID)
        } label: {
            Label { Text(lab: "Today") } icon: { Image(systemName: Symbol.today) }
        }
        Button {
            store.setDue(.allDay(today), evening: true, for: taskID)
        } label: {
            Label { Text(lab: "This Evening") } icon: { Image(systemName: Symbol.evening) }
        }
        Button {
            store.setDue(.allDay(today.adding(days: 1)), for: taskID)
        } label: {
            Label { Text(lab: "Tomorrow") } icon: { Image(systemName: "sunrise") }
        }
        Button {
            store.setDue(.allDay(today.adding(days: 5)), for: taskID)
        } label: {
            Label { Text(lab: "Next Week") } icon: { Image(systemName: "calendar.badge.clock") }
        }
        Button(role: .destructive) {
            store.setDue(nil, for: taskID)
        } label: {
            Label { Text(lab: "No Date") } icon: { Image(systemName: "calendar.badge.minus") }
        }
    }
}

struct PriorityButtons: View {
    let store: LabStore
    let taskID: TaskID

    var body: some View {
        ForEach(1...4, id: \.self) { level in
            Button {
                store.setPriority(level, for: taskID)
            } label: {
                Label {
                    level == 4 ? Text(lab: "No priority") : Text(lab: "Priority \(level)")
                } icon: {
                    Image(systemName: PriorityStyle.symbol(level))
                }
            }
        }
    }
}

/// Empty states: one large SF Symbol on a soft Iris disc, one sentence, one action.
struct LabEmptyState: View {
    let symbol: String
    let title: Text
    let message: Text
    var action: (() -> Void)?

    @ScaledMetric(relativeTo: .largeTitle) private var disc: CGFloat = 112

    var body: some View {
        VStack(spacing: Spacing.regular) {
            Image(systemName: symbol)
                .font(.system(size: disc * 0.42, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.iris)
                .frame(width: disc, height: disc)
                .background(Circle().fill(Color.iris.opacity(0.10)))
                .accessibilityHidden(true)
            title
                .font(.title2.weight(.semibold))
                .fontDesign(.rounded)
                .multilineTextAlignment(.center)
            message
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let action {
                Button(action: action) {
                    Label { Text(lab: "Add task") } icon: { Image(systemName: Symbol.add) }
                        .padding(.horizontal, Spacing.small)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, Spacing.small)
            }
        }
        .padding(Spacing.extraLarge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Today

struct TodayScreen: View {
    let store: LabStore
    let actions: PhoneActions

    var body: some View {
        let groups = store.todayGroups
        Group {
            if groups.isEmpty {
                LabEmptyState(
                    symbol: Symbol.today,
                    title: Text(lab: "Nothing planned for today"),
                    message: Text(lab: "Enjoy the free day, or plan something from your Inbox."),
                    action: actions.add)
            } else {
                List {
                    if !groups.overdue.isEmpty {
                        Section {
                            rows(groups.overdue)
                        } header: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(lab: "Overdue")
                                Spacer()
                                Menu {
                                    Button {} label: { Text(lab: "Move all to Today") }
                                    Button {} label: { Text(lab: "Pick date…") }
                                } label: {
                                    Text(lab: "Reschedule")
                                        .font(.subheadline.weight(.medium))
                                }
                                .foregroundStyle(.iris)
                            }
                            .labSectionHeader()
                        }
                    }
                    if !groups.day.isEmpty {
                        Section {
                            rows(groups.day)
                        } header: {
                            if !groups.overdue.isEmpty {
                                Text(lab: "Today").labSectionHeader()
                            }
                        }
                    }
                    if !groups.evening.isEmpty {
                        Section {
                            rows(groups.evening)
                        } header: {
                            Label {
                                Text(lab: "This Evening")
                            } icon: {
                                Image(systemName: Symbol.evening)
                                    .foregroundStyle(.indigo)
                            }
                            .labSectionHeader()
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(Text(lab: "Today"))
        .navigationSubtitle(Text(LabStore.now, format: .dateTime.weekday(.wide).day().month(.wide)))
        .toolbar { AccountToolbarItem(action: actions.showSettings) }
    }

    private func rows(_ tasks: [TaskItem]) -> some View {
        ForEach(tasks) { task in
            PhoneTaskRow(task: task, store: store, context: .today, actions: actions)
        }
    }
}

// MARK: - Inbox

struct InboxScreen: View {
    let store: LabStore
    let actions: PhoneActions

    var body: some View {
        let tasks = store.inbox
        Group {
            if tasks.isEmpty {
                LabEmptyState(
                    symbol: Symbol.inbox,
                    title: Text(lab: "Inbox zero"),
                    message: Text(lab: "Everything you capture lands here first."),
                    action: actions.add)
            } else {
                List {
                    ForEach(tasks) { task in
                        PhoneTaskRow(task: task, store: store, context: .inbox, actions: actions)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(Text(lab: "Inbox"))
        .navigationSubtitle(Text(lab: "\(tasks.count) to sort"))
        .toolbar { AccountToolbarItem(action: actions.showSettings) }
    }
}

// MARK: - Upcoming

struct UpcomingScreen: View {
    let store: LabStore
    let actions: PhoneActions

    @State private var selectedDay: CalendarDay?

    var body: some View {
        let days = store.upcomingDays
        // The next seven days always show, free or not; later days only with tasks.
        let shown = days.enumerated().filter { $0.offset < 7 || !$0.element.tasks.isEmpty }.map(\.element)
        ScrollViewReader { proxy in
            List {
                ForEach(shown) { day in
                    Section {
                        if day.tasks.isEmpty {
                            Text(lab: "Nothing planned")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                        } else {
                            ForEach(day.tasks) { task in
                                PhoneTaskRow(task: task, store: store, context: .upcomingDay, actions: actions)
                            }
                        }
                    } header: {
                        DayHeader(day: day.day, today: store.today)
                            .id(day.day)
                    }
                }
            }
            .listStyle(.plain)
            .safeAreaBar(edge: .top) {
                WeekStrip(store: store, selection: $selectedDay)
            }
            .onChange(of: selectedDay) { _, day in
                guard let day else { return }
                withAnimation(.snappy) { proxy.scrollTo(day, anchor: .top) }
            }
        }
        .navigationTitle(Text(lab: "Upcoming"))
        .navigationSubtitle(Text(LabStore.now, format: .dateTime.month(.wide).year()))
        .toolbar { AccountToolbarItem(action: actions.showSettings) }
    }
}

/// The week strip under the Upcoming title, in a system bar slot so the scroll edge
/// effect applies. A dot marks days with tasks (the dot is decoration; VoiceOver reads
/// the count).
struct WeekStrip: View {
    let store: LabStore
    @Binding var selection: CalendarDay?

    @Environment(\.calendar) private var calendar

    var body: some View {
        let days = (0..<7).map { store.today.adding(days: $0) }
        let upcoming = store.upcomingDays
        let todayCount = store.todayCount
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                let count = day == store.today ? todayCount : (upcoming.first { $0.day == day }?.tasks.count ?? 0)
                let isSelected = selection == day || (selection == nil && day == store.today)
                Button {
                    selection = day
                } label: {
                    VStack(spacing: Spacing.tight) {
                        Text((day.start(in: calendar) ?? LabStore.now), format: .dateTime.weekday(.narrow))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(verbatim: "\(day.day)")
                            .font(.body.weight(isSelected ? .bold : .regular))
                            .fontDesign(.rounded)
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .frame(width: 36, height: 36)
                            .background {
                                if isSelected { Circle().fill(Color.iris) }
                            }
                        Circle()
                            .fill(count > 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.clear))
                            .frame(width: 4, height: 4)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text((day.start(in: calendar) ?? LabStore.now), format: .dateTime.weekday(.wide).day().month()))
                .accessibilityValue(Text(lab: "\(count) tasks"))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, Spacing.small)
        .padding(.bottom, Spacing.tight)
    }
}

// MARK: - Projects

struct ProjectsScreen: View {
    let store: LabStore
    let actions: PhoneActions

    var body: some View {
        List {
            Section {
                ForEach(store.projectTree) { entry in
                    NavigationLink(value: PhoneRoute.project(entry.project.id)) {
                        ProjectRow(store: store, project: entry.project, depth: entry.depth)
                    }
                }
            } header: {
                Text(lab: "Projects")
            }

            Section {
                ForEach(store.labels) { label in
                    NavigationLink(value: PhoneRoute.label(label.id)) {
                        HStack {
                            Label {
                                Text(verbatim: label.name)
                            } icon: {
                                Image(systemName: "tag.fill")
                                    .foregroundStyle(UserColor.color(label.color) ?? .secondary)
                            }
                            Spacer()
                            Text(verbatim: "\(store.tasks(withLabel: label.id).count)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            } header: {
                Text(lab: "Labels")
            }

            Section {
                NavigationLink(value: PhoneRoute.project(ProjectID("completed"))) {
                    Label {
                        Text(lab: "Completed")
                    } icon: {
                        Image(systemName: Symbol.completed)
                            .foregroundStyle(.green)
                    }
                }
            } footer: {
                Text(lab: "Projects, sections and labels come from your OpenTodo server.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text(lab: "Projects"))
        .toolbar { AccountToolbarItem(action: actions.showSettings) }
    }
}

struct ProjectRow: View {
    let store: LabStore
    let project: Project
    var depth = 0

    @ScaledMetric(relativeTo: .body) private var indent: CGFloat = 22

    var body: some View {
        HStack(spacing: Spacing.medium) {
            ProjectGlyph(color: project.color, progress: store.progress(project.id))
            Text(verbatim: project.name)
                .lineLimit(2)
            Spacer(minLength: Spacing.small)
            let count = store.openCount(project.id)
            if count > 0 {
                Text(verbatim: "\(count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.leading, CGFloat(min(depth, 2)) * indent)
        .accessibilityElement(children: .combine)
    }
}

struct ProjectScreen: View {
    let store: LabStore
    let projectID: ProjectID
    let actions: PhoneActions

    @State private var showsCompleted = false

    var body: some View {
        if projectID == ProjectID("completed") {
            CompletedScreen(store: store, actions: actions)
        } else if let project = store.project(projectID) {
            content(project)
        }
    }

    private func content(_ project: Project) -> some View {
        let groups = store.groups(in: project.id)
        return List {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(group.tasks) { task in
                        PhoneTaskRow(task: task, store: store, context: .project, actions: actions)
                    }
                    if group.tasks.isEmpty {
                        Text(lab: "No open tasks")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                } header: {
                    if let section = group.section {
                        SectionHeading(name: section.name, count: group.tasks.count)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(Text(verbatim: project.name))
        .navigationSubtitle(
            Text(lab: "\(store.openCount(project.id)) open · \(store.doneCount(project.id)) done"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(isOn: $showsCompleted) {
                        Label { Text(lab: "Show completed") } icon: { Image(systemName: Symbol.completed) }
                    }
                    Menu {
                        Button {} label: { Text(lab: "Manual") }
                        Button {} label: { Text(lab: "Date") }
                        Button {} label: { Text(lab: "Priority") }
                    } label: {
                        Label { Text(lab: "Sort by") } icon: { Image(systemName: "arrow.up.arrow.down") }
                    }
                } label: {
                    Label { Text(lab: "More") } icon: { Image(systemName: "ellipsis") }
                }
            }
        }
    }
}

/// A section heading inside a project: the name strong, a hairline under it.
struct SectionHeading: View {
    let name: String
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: name)
                    .font(.title3.weight(.semibold))
                Spacer()
                Text(verbatim: "\(count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Rectangle()
                .fill(.separator)
                .frame(height: 1)
        }
        .foregroundStyle(.primary)
        .textCase(nil)
        .padding(.top, Spacing.small)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct LabelScreen: View {
    let store: LabStore
    let labelID: LabelID
    let actions: PhoneActions

    var body: some View {
        let label = store.labels.first { $0.id == labelID }
        List {
            ForEach(store.tasks(withLabel: labelID)) { task in
                PhoneTaskRow(task: task, store: store, actions: actions)
            }
        }
        .listStyle(.plain)
        .navigationTitle(Text(verbatim: label?.name ?? ""))
    }
}

/// The review step: what got done, newest first.
struct CompletedScreen: View {
    let store: LabStore
    let actions: PhoneActions

    var body: some View {
        List {
            ForEach(store.tasks.filter(\.isCompleted)) { task in
                PhoneTaskRow(task: task, store: store, actions: actions)
            }
        }
        .listStyle(.plain)
        .navigationTitle(Text(lab: "Completed"))
    }
}

// MARK: - Search

struct SearchScreen: View {
    let store: LabStore
    let query: String
    let actions: PhoneActions

    var body: some View {
        let results = store.search(query)
        List {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Section {
                    ForEach(Array(store.projectTree.prefix(4))) { entry in
                        NavigationLink(value: PhoneRoute.project(entry.project.id)) {
                            ProjectRow(store: store, project: entry.project)
                        }
                    }
                } header: {
                    Text(lab: "Go to")
                } footer: {
                    Text(lab: "Search looks through titles and notes on this iPhone. Nothing you type is sent.")
                }
            } else {
                if !results.tasks.isEmpty {
                    Section {
                        ForEach(results.tasks) { task in
                            PhoneTaskRow(task: task, store: store, actions: actions)
                        }
                    } header: {
                        Text(lab: "Tasks")
                    }
                }
                if !results.projects.isEmpty {
                    Section {
                        ForEach(results.projects) { project in
                            NavigationLink(value: PhoneRoute.project(project.id)) {
                                ProjectRow(store: store, project: project)
                            }
                        }
                    } header: {
                        Text(lab: "Projects")
                    }
                }
                Section {
                    Button(action: actions.add) {
                        Label {
                            Text(lab: "Add “\(query)” as task")
                        } icon: {
                            Image(systemName: "plus.circle.fill")
                                .symbolRenderingMode(.hierarchical)
                        }
                    }
                    .foregroundStyle(.iris)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text(lab: "Search"))
    }
}
#endif
