import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A sibling of the navigation link so disclosure never opens the inspector or editor.
struct TaskOutlineRow<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.locale) private var locale
    let entry: TaskTree.Row
    let tree: TaskTree
    @ViewBuilder let content: () -> Content

    var body: some View {
        if entry.depth == 0 && entry.total == 0 {
            content()
        } else {
            outline
                #if os(iOS)
                // The list's selection is the task, also for a row inside the stack.
                .tag(entry.id)
                // The stack is the list row, so the link's insets no longer reach the list.
                .taskListRowInsets()
                #endif
        }
    }

    /// What VoiceOver reads for the subtasks' toggle: "1 of 3 done, Expanded", not "1/3",
    /// which it reads as a fraction (audit H-11).
    static func disclosureValue(done: Int, total: Int, isExpanded: Bool, locale: Locale) -> String {
        let state = Bundle.main.localizedString(
            forKey: isExpanded ? "Expanded" : "Collapsed", value: nil, table: "QuickAdd",
            localizations: [locale.language])
        return "\(SubtaskProgress.spokenText(done: done, total: total, locale: locale)), \(state)"
    }

    private var outline: some View {
        HStack(spacing: 6) {
            content()
            if entry.total > 0 {
                let count = Text(verbatim: SubtaskProgress.text(done: entry.done, total: entry.total))
                let progress =
                    count
                    .font(.subheadline.monospacedDigit())
                    .fixedSize()
                if entry.done < entry.total {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { tree.toggle(entry.id) }
                    } label: {
                        HStack(spacing: 5) {
                            progress
                            Image(systemName: "chevron.forward")
                                .rotationEffect(.degrees(entry.expanded ? (direction == .rightToLeft ? -90 : 90) : 0))
                                .font(.caption.bold())
                                .frame(width: 12)
                        }
                        #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        #else
                        .frame(minHeight: 26)
                        #endif
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    // The count and chevron alone don't say what they open (audit F-20).
                    .help(Text("Subtasks", tableName: "TaskDetail"))
                    #endif
                    .accessibilityLabel(Text("Subtasks", tableName: "TaskDetail"))
                    // Open or closed in words: a disclosure is not a selection.
                    .accessibilityValue(
                        Text(
                            verbatim: Self.disclosureValue(
                                done: entry.done, total: entry.total, isExpanded: entry.expanded, locale: locale)))
                    .accessibilityIdentifier("subtasks-toggle-\(entry.id.rawValue)")
                } else {
                    progress.foregroundStyle(.secondaryText)
                        .accessibilityLabel(Text("Subtasks", tableName: "TaskDetail"))
                        .accessibilityValue(
                            Text(
                                verbatim: SubtaskProgress.spokenText(
                                    done: entry.done, total: entry.total, locale: locale)))
                }
            }
        }
        .padding(.leading, CGFloat(min(entry.depth, 6)) * 16)
    }
}

/// What ← and → do on the selected row of a list's outline (audit F-6), as in Finder's list
/// view: → shows a task's subtasks, ← hides them, and ← on a subtask (or on a task whose
/// subtasks are hidden) goes up to the task above it. Mirrored right to left.
enum OutlineKeyAction: Equatable {
    /// Show the row's subtasks.
    case expand
    /// Hide the row's subtasks.
    case collapse
    /// Select the row's parent task.
    case select(TaskID)

    /// - Parameters:
    ///   - forward: → left to right, ← right to left.
    ///   - hasOpenSubtasks: The row has the subtasks toggle: some subtask is open.
    ///   - isExpanded: Its subtasks are shown.
    ///   - parent: The parent task, when the list shows its row.
    /// `nil` when the key does nothing here, so the list keeps it.
    init?(forward: Bool, hasOpenSubtasks: Bool, isExpanded: Bool, parent: TaskID?) {
        if forward {
            guard hasOpenSubtasks, !isExpanded else { return nil }
            self = .expand
        } else if hasOpenSubtasks, isExpanded {
            self = .collapse
        } else if let parent {
            self = .select(parent)
        } else {
            return nil
        }
    }

    /// Whether `key` is the forward arrow in `layoutDirection`.
    static func isForward(_ key: KeyEquivalent, layoutDirection: LayoutDirection) -> Bool {
        (key == .rightArrow) == (layoutDirection == .leftToRight)
    }
}
