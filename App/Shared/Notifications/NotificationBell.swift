import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The notifications bell: a bar button with a dot while something is unread. It opens the
/// list of missed reminders and team activity (``NotificationListModel``), in a popover on
/// the Mac and a sheet on iPhone.
///
/// `onOpen` shows a task of `lists`; the list is closed first. The button is a `Label` with
/// a symbol image, so an iPhone's vertical bar shows it (issue #187).
struct NotificationBell: View {
    let lists: TaskLists
    let onOpen: @MainActor (TaskID) -> Void

    init(lists: TaskLists, onOpen: @escaping @MainActor (TaskID) -> Void) {
        self.lists = lists
        self.onOpen = onOpen
    }

    var body: some View {
        // Another account's lists start with a model of their own.
        NotificationBellButton(lists: lists, onOpen: onOpen)
            .id(ObjectIdentifier(lists))
    }
}

private struct NotificationBellButton: View {
    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.clear
    let onOpen: @MainActor (TaskID) -> Void
    @State private var model: NotificationListModel
    @State private var isPresented = false

    init(lists: TaskLists, onOpen: @escaping @MainActor (TaskID) -> Void) {
        self.onOpen = onOpen
        let reminders = AppReminders.shared
        _model = State(
            initialValue: NotificationListModel(
                lists: lists, inbox: reminders.inbox, reminders: reminders.settings, team: reminders.team.settings))
    }

    var body: some View {
        let hasUnread = model.unreadCount > 0
        Button {
            isPresented.toggle()
        } label: {
            Label {
                Text("Notifications", tableName: "NotificationBell")
            } icon: {
                SidebarGlyph(icon: .bell, style: sidebarStyle)
                    .overlay(alignment: .topTrailing) {
                        if hasUnread {
                            Circle().fill(StatusTint(.attention)).frame(width: 8, height: 8)
                        }
                    }
            }
        }
        .help(Text("Notifications", tableName: "NotificationBell"))
        .accessibilityLabel(Text("Notifications", tableName: "NotificationBell"))
        .accessibilityValue(
            hasUnread
                ? Text("\(model.unreadCount) unread", tableName: "NotificationBell")
                : Text("No unread notifications", tableName: "NotificationBell")
        )
        .accessibilityIdentifier("notification-bell")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            NotificationPanel(model: model) { taskID in
                isPresented = false
                onOpen(taskID)
            } onClose: {
                isPresented = false
            }
        }
        .task { await model.run() }
    }
}

/// The bell's list with All and Unread, each entry's read mark, and Mark All as Read.
struct NotificationPanel: View {
    @Bindable var model: NotificationListModel
    let onOpen: @MainActor (TaskID) -> Void
    let onClose: @MainActor () -> Void

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text("Notifications", tableName: "NotificationBell")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                markAllRead
            }
            .padding([.horizontal, .top])
            filter.padding()
            Divider()
            content
        }
        .frame(width: 360, height: 440)
        #else
        NavigationStack {
            VStack(spacing: 0) {
                filter
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                content
            }
            .navigationTitle(Text("Notifications", tableName: "NotificationBell"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { markAllRead }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onClose) {
                        barButtonLabel(Text("Close", tableName: "NotificationBell"), systemImage: "xmark")
                    }
                    .accessibilityIdentifier("notifications-close")
                }
            }
        }
        // Where the popover stays one (a wide window); the sheet ignores it.
        .frame(idealWidth: 380, idealHeight: 520)
        #endif
    }

    private var markAllRead: some View {
        Button {
            model.markAllRead()
        } label: {
            barButtonLabel(
                Text("Mark All as Read", tableName: "NotificationBell"), systemImage: "checkmark.circle")
        }
        .disabled(model.unreadCount == 0)
        .accessibilityIdentifier("notifications-mark-all-read")
    }

    private var filter: some View {
        Picker(selection: $model.filter) {
            Text("All", tableName: "NotificationBell")
                .tag(NotificationListModel.Filter.all)
            Text("Unread (\(model.unreadCount))", tableName: "NotificationBell")
                .tag(NotificationListModel.Filter.unread)
        } label: {
            Text("Show", tableName: "NotificationBell")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier("notifications-filter")
    }

    @ViewBuilder
    private var content: some View {
        if !model.hasLoaded {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.shownItems.isEmpty {
            empty
        } else {
            List(model.shownItems) { item in
                NotificationRow(item: item, isUnread: model.isUnread(item)) {
                    Task {
                        if let taskID = await model.open(item) { onOpen(taskID) }
                    }
                } markRead: {
                    model.markRead(item)
                }
            }
            .listStyle(.plain)
            .accessibilityIdentifier("notifications-list")
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label {
                if model.filter == .unread {
                    Text("No unread notifications", tableName: "NotificationBell")
                } else {
                    Text("No notifications", tableName: "NotificationBell")
                }
            } icon: {
                Image(systemName: "bell")
            }
        } description: {
            if model.isOff {
                Text(
                    "Turn on reminders or shared task notifications in Settings › Notifications to see them here.",
                    tableName: "NotificationBell")
            } else {
                Text(
                    "Reminders whose time has passed and what others do in shared tasks appear here.",
                    tableName: "NotificationBell")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("notifications-empty")
    }
}

/// One entry: what happened, the task, a comment's first words and when. The entry opens the
/// task; the dot beside an unread one is a button of its own that marks it read.
private struct NotificationRow: View {
    let item: NotificationItem
    let isUnread: Bool
    let open: () -> Void
    let markRead: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: symbol)
                        .foregroundStyle(.secondaryText)
                        .frame(minWidth: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: headline)
                            .font(.subheadline.weight(isUnread ? .semibold : .regular))
                        Text(verbatim: task)
                            .lineLimit(2)
                        if let excerpt {
                            Text(verbatim: excerpt)
                                .font(.subheadline)
                                .foregroundStyle(.secondaryText)
                                .lineLimit(2)
                        }
                        Text(item.at, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isUnread ? Text("Unread", tableName: "NotificationBell") : Text(verbatim: ""))
            .accessibilityHint(Text("Opens the task", tableName: "NotificationBell"))
            .accessibilityIdentifier("notification-\(item.id)")
            if isUnread {
                Button(action: markRead) {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.accentText)
                        .frame(width: dotTarget, height: dotTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Mark as Read", tableName: "NotificationBell"))
                .accessibilityLabel(Text("Mark as Read", tableName: "NotificationBell"))
                .accessibilityValue(Text(verbatim: task))
                .accessibilityIdentifier("notification-read-\(item.id)")
            }
        }
        .contextMenu {
            if isUnread {
                Button(action: markRead) { Text("Mark as Read", tableName: "NotificationBell") }
            }
        }
    }

    #if os(macOS)
    private let dotTarget: CGFloat = 24
    #else
    private let dotTarget: CGFloat = 44
    #endif

    /// The system notification's own words ("Ben commented").
    private var headline: String {
        switch item.content {
        case let .team(request): UserNotificationTeamPoster.title(request)
        case .reminder: String(localized: "Reminder", table: "NotificationBell")
        }
    }

    private var task: String { item.title ?? String(localized: "A task with a hidden title", table: "NotificationBell") }

    private var excerpt: String? {
        guard case let .team(request) = item.content else { return nil }
        return request.excerpt
    }

    private var symbol: String {
        guard case let .team(request) = item.content else { return "alarm" }
        return switch request.kind {
        case .assigned: "person.crop.circle.badge.plus"
        case .completed: "checkmark.circle"
        case .reopened: "arrow.uturn.backward.circle"
        case .commented: "text.bubble"
        }
    }
}
