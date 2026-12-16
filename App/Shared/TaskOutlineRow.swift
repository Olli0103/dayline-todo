import OpenTodoDesignSystem
import OpenTodoFeatures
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

    /// What VoiceOver reads for the subtasks' toggle: "1/3, Expanded".
    static func disclosureValue(done: Int, total: Int, isExpanded: Bool, locale: Locale) -> String {
        let state =
            isExpanded
            ? String(localized: "Expanded", table: "QuickAdd", locale: locale)
            : String(localized: "Collapsed", table: "QuickAdd", locale: locale)
        return "\(done)/\(total), \(state)"
    }

    private var outline: some View {
        HStack(spacing: 6) {
            content()
            if entry.total > 0 {
                let count = Text(verbatim: "\(entry.done)/\(entry.total)")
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
                        .accessibilityValue(count)
                }
            }
        }
        .padding(.leading, CGFloat(min(entry.depth, 6)) * 16)
    }
}
