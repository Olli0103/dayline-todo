#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A task in the Mac list: the design system's ``TaskRow`` (the same row as on
/// iPhone: completion circle, full title, one metadata line with due date, deadline,
/// project with its colour dot (``ProjectColorDot``), label chips, priority and sync
/// status; the same VoiceOver reading), with the Mac's refresh and spacing.
///
/// **Selection (issue #91, finding F3; issue #117).** The shared row is
/// selection-aware: on the accent-coloured selection fill its colours (overdue red,
/// the deadline's orange, priority red and orange, the sync problem orange, the accent
/// of a done circle, the secondary text) become the selected-row foreground, as
/// Apple documents for custom styles in `EnvironmentValues.backgroundProminence`. A
/// selected row of an inactive list (grey fill, standard prominence) passes
/// ``isSelected``, so the status colours give way there too: red on that grey is below
/// 4.5:1. The words still say "Overdue", "Deadline passed", "Not synced"; the colour
/// only adds to them.
struct MacTaskRow: View {
    let task: TaskItem
    let projectName: String?
    /// The project's `color` as the server sends it (``ProjectColorDot``).
    let projectColor: String?
    /// The names of the task's labels, in list order (``LabelsModel``).
    var labelNames: [String] = []
    /// Who the task is assigned to, when it is someone other than the user (issue #159).
    var assigneeName: String?
    /// The assignee of a task in a shared project, drawn at the trailing edge (issue #397).
    var assigneeAvatar: TeamModel.RowAvatar?
    let context: TaskRowContext
    /// Whether the list's selection is this row (active or inactive list).
    let isSelected: Bool
    /// `false` in a project the user may only view (issue #159): the circle is off.
    var isCompletionEnabled = true
    let onToggleCompletion: () -> Void
    let onRetrySync: () -> Void
    /// Commands bound to this task. Viewer rows have no mutation commands.
    var commands: MacSelectionCommands?
    /// Opens the task in the inspector, as Return and a double-click do; also for a row
    /// the user may only view.
    var onOpen: (() -> Void)?
    @Environment(\.whenPresenter) private var whenPresenter

    var body: some View {
        // The assignee's picture or initial at the trailing edge, only in a shared project
        // (issue #397); a row without one builds nothing for it.
        HStack(spacing: 8) {
            timedRow
            if let assigneeAvatar {
                TaskRowAvatar(avatar: assigneeAvatar)
            }
        }
        .modifier(TaskRowSizing())
        .accessibilityIdentifier("task-row-\(task.id.rawValue)")
        .whenAnchor(.task(task.id))
    }

    private var timedRow: some View {
        // Refreshes due texts, so "Today" becomes "Overdue since yesterday" at midnight.
        TimelineView(.everyMinute) { timeline in
            TaskRow(
                task: task,
                projectName: projectName,
                projectColor: projectColor,
                labelNames: labelNames,
                assigneeName: assigneeName,
                isAssignedToUser: assigneeAvatar?.isUser ?? false,
                context: context,
                now: timeline.date,
                isSelected: isSelected,
                isCompletionEnabled: isCompletionEnabled,
                onToggleCompletion: onToggleCompletion,
                onRetrySync: onRetrySync
            )
            // VoiceOver's default action (VO-Space) opens the task like Return and a
            // double-click do; without it the row had named actions but nothing to press
            // (issue #413, the Accessibility Inspector's action warning).
            .accessibilityAction {
                onOpen?()
            }
            .accessibilityActions {
                if let commands {
                    // The context menu's Edit Title and Skip, which had no counterpart here.
                    if let editTitle = commands.editTitle {
                        Button(action: editTitle) {
                            Text("Edit Title", tableName: "Mac")
                        }
                    }
                    if let skip = commands.skip {
                        Button(action: skip) {
                            Text("Skip", tableName: "Mac")
                        }
                    }
                    if let whenPresenter {
                        Button {
                            whenPresenter.present([task], anchor: .task(task.id))
                        } label: {
                            Text("Schedule", tableName: "Mac")
                        }
                    }
                    Button(action: commands.pickProject) {
                        Text("Move to Project…", tableName: "Mac")
                    }
                    if let delete = commands.delete {
                        Button(action: delete) {
                            Text("Delete", tableName: "TaskTrees")
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Previews

/// Every row state the issues ask about (#91, #117), unselected and selected, in a real
/// selectable list (the selection fill comes from the system): overdue with P1, a
/// deadline today, tomorrow's task with labels, a passed deadline, a failed change, a
/// deadline-only task and a done one.
private struct MacTaskRowPreview: View {
    @State private var selection: Set<TaskID>

    private static let now = Date()
    private static var today: CalendarDay { CalendarDay(now, in: .current) }

    private static let tasks: [TaskItem] = [
        TaskItem(
            id: "overdue-p1", title: "Submit expense report", due: .allDay(today.adding(days: -2)),
            priority: 1, projectID: "work", createdAt: now),
        TaskItem(
            id: "deadline-today", title: "Return the signed contract", priority: 2, deadline: today,
            projectID: "work", createdAt: now),
        TaskItem(
            id: "p2", title: "Call the plumber", due: .allDay(today.adding(days: 1)), priority: 2,
            createdAt: now),
        TaskItem(
            id: "deadline-passed", title: "Cancel the gym membership", due: .allDay(today.adding(days: 2)),
            deadline: today.adding(days: -1), createdAt: now),
        TaskItem(
            id: "failed", title: "Renew passport", due: .allDay(today.adding(days: -1)), createdAt: now,
            syncState: .failed(.offline)),
        TaskItem(
            id: "deadline-later", title: "Print the holiday photos", deadline: today.adding(days: 4),
            createdAt: now),
        TaskItem(id: "done", title: "Water the plants", completedAt: now, projectID: "work", createdAt: now),
    ]

    private static let labels: [TaskID: [String]] = [
        "p2": ["Errands", "Home", "Quick"],
        "overdue-p1": ["Paperwork"],
    ]

    init(selected: Set<TaskID>) {
        _selection = State(initialValue: selected)
    }

    var body: some View {
        List(selection: $selection) {
            ForEach(Self.tasks) { task in
                MacTaskRow(
                    task: task,
                    projectName: task.projectID == nil ? nil : "Work",
                    projectColor: "#1c7ed6",
                    labelNames: Self.labels[task.id] ?? [],
                    context: .standard,
                    isSelected: selection.contains(task.id),
                    onToggleCompletion: {},
                    onRetrySync: {}
                )
                .tag(task.id)
            }
        }
        .frame(width: 520, height: 560)
    }
}

#Preview("Rows, selected") {
    MacTaskRowPreview(selected: ["overdue-p1", "deadline-passed", "failed"])
}

#Preview("Rows, selected, dark") {
    MacTaskRowPreview(selected: ["overdue-p1", "deadline-today", "failed"])
        .previewVariant(PreviewVariant(colorScheme: .dark))
}

#Preview("Rows, selected, increased contrast") {
    MacTaskRowPreview(selected: ["overdue-p1", "deadline-today", "done"])
        .previewVariant(PreviewVariant(increasedContrast: true))
}

#Preview("Rows, selected, dark, increased contrast") {
    MacTaskRowPreview(selected: ["p2", "deadline-passed", "failed"])
        .previewVariant(PreviewVariant(colorScheme: .dark, increasedContrast: true))
}

#Preview("Rows, largest text") {
    MacTaskRowPreview(selected: ["overdue-p1"])
        .previewVariant(PreviewVariant(dynamicTypeSize: PreviewVariant.largestTextSize))
}
#endif
