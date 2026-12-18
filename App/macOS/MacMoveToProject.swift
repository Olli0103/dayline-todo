#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Task › Move to Project… (⇧⌘M): a sheet to move the selected task, or the selected
/// tasks (issue #194), with the keyboard only. Type to filter the projects, ↑/↓ to pick, Return to move, Esc to cancel. The
/// move is the same undoable command as the Move to Project submenu (``TaskLists``'s
/// `move(_:toProject:)`), so Edit › Undo names it.
struct MacMoveToProjectSheet: View {
    /// Where the task can go.
    enum Choice: Hashable {
        case noProject
        case project(ProjectID)
    }

    /// The tasks to move: one, or several (one undo step).
    let tasks: [TaskItem]
    /// Every project the tasks can move to, depth-first, in display order: not the ones the
    /// user may only view (``TaskLists/moveTargets``).
    let projects: [ProjectRow]
    let onMove: (ProjectID?) -> Void

    @State private var query = ""
    @State private var highlighted: Choice?
    @State private var hasCommitted = false
    @FocusState private var isFilterFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            TextField(text: $query) {
                Text("Filter Projects", tableName: "Mac")
            }
            .textFieldStyle(.roundedBorder)
            .focused($isFilterFocused)
            .onKeyPress(.downArrow) { moveHighlight(by: 1) }
            .onKeyPress(.upArrow) { moveHighlight(by: -1) }
            .onSubmit(commit)
            .accessibilityIdentifier("move-filter")

            ScrollViewReader { proxy in
                List(selection: $highlighted) {
                    ForEach(choices, id: \.choice) { row in
                        choiceRow(row)
                            .tag(row.choice)
                    }
                }
                // ↑ and ↓ in the filter field move the highlight; the list follows it, also
                // to a project below the fold (audit F-15).
                .onChange(of: highlighted) { _, choice in
                    if let choice { proxy.scrollTo(choice) }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 220)
            .overlay {
                if choices.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .accessibilityIdentifier("move-choices")

            HStack {
                Spacer()
                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text("Cancel", tableName: "Mac")
                }
                .keyboardShortcut(.cancelAction)
                Button(action: commit) {
                    Text("Move", tableName: "Mac")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(highlighted == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            highlighted = choices.first?.choice
            isFilterFocused = true
        }
        .onChange(of: query) {
            highlighted = choices.first?.choice
        }
    }

    private var title: Text {
        if tasks.count == 1, let task = tasks.first {
            return Text("Move “\(TaskTitlePresentation.text(task.title))” to", tableName: "Mac")
        }
        return Text("Move \(tasks.count) tasks to", tableName: "Selection")
    }

    // MARK: - Choices

    private struct Row {
        var choice: Choice
        var name: String
        var depth: Int
        var color: String?
    }

    /// "No Project" (without a filter) and the projects whose name contains the
    /// filter; indented by depth when unfiltered.
    private var choices: [Row] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [Row] = []
        if filter.isEmpty {
            rows.append(Row(choice: .noProject, name: String(localized: "No Project", table: "Mac"), depth: 0))
        }
        // An encrypted name never matches: its stored value is not what the row shows.
        for row in projects
        where filter.isEmpty
            || (!EncryptedValue.isEncrypted(row.project.name) && row.project.name.localizedStandardContains(filter))
        {
            rows.append(
                Row(
                    choice: .project(row.id), name: row.project.name, depth: filter.isEmpty ? min(row.depth, 4) : 0,
                    color: row.project.color))
        }
        return rows
    }

    /// The project every task is in is checked; none when they are in different ones.
    private func isCurrent(_ choice: Choice) -> Bool {
        guard let first = tasks.first, tasks.allSatisfy({ $0.projectID == first.projectID }) else { return false }
        switch choice {
        case .noProject: return first.projectID == nil
        case let .project(id): return first.projectID == id
        }
    }

    private func choiceRow(_ row: Row) -> some View {
        HStack(spacing: 8) {
            Group {
                if case .noProject = row.choice {
                    Image(systemName: "tray")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                } else {
                    ProjectColorDot(row.color)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 14)
            Group {
                if case .noProject = row.choice {
                    Text(verbatim: row.name)
                } else {
                    Text(projectName: row.name)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isCurrent(row.choice) {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isCurrent(row.choice) ? Text("Current project", tableName: "Mac") : Text(verbatim: ""))
        // The keyboard stays in the filter field: VoiceOver hears which project Return picks.
        .accessibilityAddTraits(highlighted == row.choice ? .isSelected : [])
    }

    // MARK: - Keys

    private func moveHighlight(by offset: Int) -> KeyPress.Result {
        let all = choices.map(\.choice)
        guard !all.isEmpty else { return .ignored }
        let index = highlighted.flatMap { all.firstIndex(of: $0) } ?? (offset > 0 ? -1 : all.count)
        highlighted = all[min(max(index + offset, 0), all.count - 1)]
        return .handled
    }

    private func commit() {
        guard !hasCommitted, let highlighted else { return }
        hasCommitted = true
        switch highlighted {
        case .noProject: onMove(nil)
        case let .project(id): onMove(id)
        }
        dismiss()
    }
}
#endif
