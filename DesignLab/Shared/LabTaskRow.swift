import OpenTodoDesignSystem
import OpenTodoModel
import SwiftUI

/// What a row may leave out because the view already says it (docs/design.md: no
/// "Today" in Today, no project inside that project, no date under an Upcoming day).
struct RowContext: Hashable {
    enum DueStyle: Hashable {
        /// "Tomorrow, 09:30", "Overdue since yesterday".
        case full
        /// Only the time of a timed task, and overdue in words (Today, Upcoming days).
        case timeOnly
    }

    var due: DueStyle = .full
    var showsProject = true

    static let inbox = RowContext(due: .full, showsProject: false)
    static let today = RowContext(due: .timeOnly, showsProject: true)
    static let upcomingDay = RowContext(due: .timeOnly, showsProject: true)
    static let project = RowContext(due: .full, showsProject: false)
    static let everywhere = RowContext()
}

/// The concept task row (docs/ux-concept.md §3 "Task row"): one control (the circle),
/// the full title, one quiet metadata line. It extends the design system's ``TaskRow``
/// with what WP-17 and WP-27 add: priority tint, project dot, labels, deadline,
/// subtask progress and a notes hint.
struct LabTaskRow: View {
    let task: TaskItem
    let store: LabStore
    var context = RowContext.everywhere

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let meta = RowMetadata(task: task, store: store, context: context, calendar: calendar, locale: locale)
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            CompletionCircle(isCompleted: task.isCompleted, priority: task.priority) {
                withAnimation(.snappy) { store.toggleCompletion(task.id) }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: task.title)
                    .font(.body)
                    .foregroundStyle(task.isCompleted ? .secondary : .primary)
                    .strikethrough(task.isCompleted, color: .secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if meta.hasContent || (differentiateWithoutColor && PriorityStyle.tint(task.priority) != nil) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.medium) {
                            metadata(meta)
                        }
                        VStack(alignment: .leading, spacing: Spacing.tight) {
                            metadata(meta)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: meta.spoken(title: task.title, isCompleted: task.isCompleted)))
        .accessibilityAction(named: task.isCompleted ? Text(lab: "Mark as not done") : Text(lab: "Complete")) {
            store.toggleCompletion(task.id)
        }
    }

    @ViewBuilder
    private func metadata(_ meta: RowMetadata) -> some View {
        if differentiateWithoutColor, PriorityStyle.tint(task.priority) != nil {
            Text(verbatim: "P\(task.priority)")
                .fontWeight(.semibold)
        }
        if let due = meta.due {
            Label {
                Text(verbatim: due.text)
            } icon: {
                Image(systemName: due.symbol)
            }
            .foregroundStyle(due.isOverdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .fontWeight(due.isOverdue ? .medium : nil)
        }
        if let deadline = meta.deadline {
            Label {
                Text(verbatim: deadline.text)
            } icon: {
                Image(systemName: Symbol.deadline)
            }
            .foregroundStyle(deadline.isUrgent ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        if let project = meta.project {
            HStack(spacing: 5) {
                ColorDot(color: project.color)
                Text(verbatim: meta.projectText ?? project.name)
            }
        }
        ForEach(meta.labels) { label in
            Label {
                Text(verbatim: label.name)
            } icon: {
                Image(systemName: "tag")
            }
        }
        if meta.hiddenLabelCount > 0 {
            Text(verbatim: "+\(meta.hiddenLabelCount)")
        }
        if let progress = meta.subtaskProgress {
            Label {
                Text(verbatim: progress)
            } icon: {
                Image(systemName: Symbol.subtasks)
            }
        }
        if meta.hasNotes {
            Image(systemName: Symbol.notes)
        }
    }
}

/// The completion circle: an empty circle (priority-tinted for P1/P2), a filled
/// checkmark when done. 44×44 pt hit area; success haptic; the symbol change bounces
/// unless Reduce Motion is on.
struct CompletionCircle: View {
    let isCompleted: Bool
    let priority: Int
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tint = PriorityStyle.tint(priority)
        Button(action: action) {
            Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                .font(.title3.weight(tint == nil ? .light : .regular))
                .foregroundStyle(isCompleted ? AnyShapeStyle(tint ?? .iris) : AnyShapeStyle(tint ?? .secondary))
                .background {
                    if let tint, !isCompleted {
                        Image(systemName: "circle.fill")
                            .font(.title3)
                            .foregroundStyle(tint.opacity(0.14))
                    }
                }
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .symbolEffect(.bounce, options: .speed(1.4), value: reduceMotion ? false : isCompleted)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(trigger: isCompleted) { old, new in
            !old && new ? .success : nil
        }
    }
}

/// What a row's metadata line says, and what VoiceOver reads (title, due, project,
/// priority, status).
private struct RowMetadata {
    struct DueText {
        var text: String
        var symbol: String
        var isOverdue: Bool
        var spoken: String
    }

    struct DeadlineText {
        var text: String
        var isUrgent: Bool
    }

    var due: DueText?
    var deadline: DeadlineText?
    var project: Project?
    var projectText: String?
    var labels: [LabLabel] = []
    var hiddenLabelCount = 0
    var subtaskProgress: String?
    var hasNotes = false
    var priority: Int

    var hasContent: Bool {
        due != nil || deadline != nil || project != nil || !labels.isEmpty || subtaskProgress != nil || hasNotes
    }

    @MainActor
    init(task: TaskItem, store: LabStore, context: RowContext, calendar: Calendar, locale: Locale) {
        priority = task.priority
        if let taskDue = task.due {
            let presentation = DuePresentation(
                due: taskDue, now: LabStore.now, calendar: calendar, locale: locale, isCompleted: task.isCompleted)
            switch context.due {
            case .full:
                due = DueText(
                    text: presentation.displayText, symbol: presentation.symbolName,
                    isOverdue: presentation.isOverdue, spoken: presentation.accessibilityLabel)
            case .timeOnly:
                if presentation.isOverdue {
                    due = DueText(
                        text: presentation.text, symbol: presentation.symbolName, isOverdue: true,
                        spoken: presentation.accessibilityLabel)
                } else if let time = taskDue.local(in: calendar).time {
                    let text = Self.format(time, calendar: calendar, locale: locale)
                    due = DueText(text: text, symbol: "clock", isOverdue: false, spoken: text)
                }
            }
        }
        if let day = store.extra(for: task).deadline {
            let days = store.today.days(until: day)
            let text: String
            switch days {
            case ..<0: text = String(localized: "Deadline passed", table: LabStrings.table, locale: locale)
            case 0: text = String(localized: "Deadline today", table: LabStrings.table, locale: locale)
            case 1: text = String(localized: "Deadline tomorrow", table: LabStrings.table, locale: locale)
            default: text = String(localized: "Deadline in \(days) days", table: LabStrings.table, locale: locale)
            }
            deadline = DeadlineText(text: text, isUrgent: days <= 1)
        }
        if context.showsProject, let project = store.project(task.projectID) {
            self.project = project
            if let section = store.section(task.sectionID) {
                projectText = "\(project.name) › \(section.name)"
            }
        }
        let all = store.labels(for: task)
        labels = Array(all.prefix(2))
        hiddenLabelCount = max(0, all.count - 2)
        let subtasks = store.subtasks(of: task.id)
        if !subtasks.isEmpty {
            subtaskProgress = "\(subtasks.filter(\.isCompleted).count)/\(subtasks.count)"
        }
        hasNotes = !(task.notes ?? "").isEmpty
    }

    func spoken(title: String, isCompleted: Bool) -> String {
        var parts = [title]
        if let due { parts.append(due.spoken) }
        if let deadline { parts.append(deadline.text) }
        if let project { parts.append(projectText ?? project.name) }
        if PriorityStyle.tint(priority) != nil { parts.append("P\(priority)") }
        parts.append(contentsOf: labels.map(\.name))
        if isCompleted { parts.append(String(localized: "Completed", table: LabStrings.table)) }
        return parts.joined(separator: ", ")
    }

    static func format(_ time: WallTime, calendar: Calendar, locale: Locale) -> String {
        var components = DateComponents()
        components.year = 2001
        components.month = 1
        components.day = 1
        components.hour = time.hour
        components.minute = time.minute
        let date = calendar.date(from: components) ?? .now
        let style = Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(style)
    }
}
