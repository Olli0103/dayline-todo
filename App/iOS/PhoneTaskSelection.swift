#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension EnvironmentValues {
    @Entry var phoneTaskSelection: PhoneTaskSelection? = nil
}

/// Select mode is on in a list below: the bars around it make way for the selection's own.
struct TaskSelectionActiveKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    /// Installs Select mode on one list with the task rows it currently shows.
    func phoneTaskSelection(lists: TaskLists, rows: [TaskItem]) -> some View {
        modifier(PhoneTaskSelectionModifier(lists: lists, rows: rows))
    }
}

private struct PhoneTaskSelectionModifier: ViewModifier {
    let lists: TaskLists
    let rows: [TaskItem]

    @State private var selection = PhoneTaskSelection()
    @State private var picker: Picker?
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    private enum Picker: Hashable, Identifiable {
        case schedule, project
        var id: Self { self }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.phoneTaskSelection, selection)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if selection.isActive {
                    PhoneSelectionToolbar(
                        count: selection.ids.count, commands: selection.commands(in: lists.team.team),
                        isApplying: selection.isApplying, onDone: selection.end, onAction: choose)
                }
            }
            // One bar while selecting, its own: the tab bar and its Add Task accessory, and
            // the wide layout's Add Task bar, step aside (audit E-15/H-6).
            .toolbarVisibility(selection.isActive ? .hidden : .automatic, for: .tabBar)
            .preference(key: TaskSelectionActiveKey.self, value: selection.isActive)
            .sheet(item: $picker, content: pickerView)
            .coversWindow(while: picker != nil)
            .onChange(of: rows, initial: true) { _, rows in selection.updateRows(rows) }
            .onChange(of: selection.isActive && !selection.isApplying ? selection.ids.count : nil) { _, count in
                if voiceOverEnabled, let count {
                    // Entered from the "…" menu, nothing is selected yet.
                    let text =
                        count == 0
                        ? String(localized: "Select Tasks", table: "PhoneSelection")
                        : String(localized: "\(count) selected", table: "PhoneSelection")
                    AccessibilityNotification.Announcement(text).post()
                }
            }
            .onDisappear {
                selection.end()
                picker = nil
            }
    }

    private func choose(_ command: BulkCommand) {
        guard selection.commands(in: lists.team.team).contains(command) else { return }
        switch command {
        case .complete:
            perform(.complete) { await lists.completeAll($0) }
        case .when:
            picker = .schedule
        case .move:
            picker = .project
        case .delete:
            perform(.delete) { await lists.deleteAll($0) }
        case .reopen, .priority:
            break
        }
    }

    @ViewBuilder
    private func pickerView(_ item: Picker) -> some View {
        switch item {
        case .schedule:
            WhenPickerView(mode: .tasks(selection.selection.openTasks), style: .sheet) { choice, time in
                picker = nil
                perform(.when) {
                    await lists.applyWhenToAll(choice, time: time, to: $0, calendar: calendar, weekend: weekend)
                }
            } onCancel: {
                picker = nil
            }
            .whenSheetPresentation()
        case .project:
            TaskRowMoveSheet(
                options: TaskRowProjectOption.options(
                    sharedProject: selection.selection.sharedProject, rows: lists.moveTargets),
                canMoveTo: lists.acceptsDrop(in:)
            ) { projectID in
                picker = nil
                guard lists.acceptsDrop(in: projectID) else { return }
                perform(.move) { await lists.moveAll($0, toProject: projectID) }
            } onCancel: {
                picker = nil
            }
        }
    }

    private func perform(_ command: BulkCommand, action: @escaping @MainActor ([TaskItem]) async -> BulkOutcome) {
        guard let batch = selection.start(command, in: lists.team.team) else { return }
        Task {
            _ = await action(batch.tasks)
            selection.finish()
        }
    }
}

/// A row's long-press menu and VoiceOver actions use the same entry into Select mode.
struct PhoneSelectTaskButton: View {
    let taskID: TaskID
    @Environment(\.phoneTaskSelection) private var selection

    var body: some View {
        if let selection {
            Button {
                selection.begin()
                selection.toggle(taskID)
            } label: {
                Label {
                    Text("Select", tableName: "PhoneSelection")
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
            }
            .disabled(selection.isApplying)
            .accessibilityIdentifier("batch-select")
        }
    }
}

/// Select in a list's "…" menu, as in Mail and Reminders: Select mode with nothing
/// selected yet. Off while the list shows no task and while Select mode is on.
struct PhoneSelectTasksButton: View {
    @Environment(\.phoneTaskSelection) private var selection

    var body: some View {
        Button {
            selection?.begin()
        } label: {
            Label {
                Text("Select", tableName: "PhoneSelection")
            } icon: {
                Image(systemName: "checkmark.circle")
            }
        }
        .disabled(selection?.canBegin != true)
        .accessibilityIdentifier("list-select")
    }
}

/// A separate bottom bar keeps the actions reachable as the list scrolls. Its symbols
/// stay compact at AX5 and each has a title in the large content viewer and VoiceOver.
/// With nothing selected (Select from the "…" menu) the count reads "Select Tasks".
struct PhoneSelectionToolbar: View {
    let count: Int
    let commands: Set<BulkCommand>
    var isApplying = false
    let onDone: () -> Void
    let onAction: (BulkCommand) -> Void

    var body: some View {
        VStack(spacing: 4) {
            // One line when the count and Done fit side by side; otherwise the count takes
            // its own line, so a word isn't broken to make room for Done ("ausge-wählt"
            // at the largest text sizes, docs/design.md "Whole words").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityIdentifier("batch-selection-count")
                    done
                }
                VStack(spacing: 0) {
                    Text(verbatim: title)
                        .keepsWordsWhole(title)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("batch-selection-count")
                    done
                }
            }
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    action(.complete, Text("Complete", tableName: "RowActions"), "checkmark", id: "complete")
                    action(.when, Text("Schedule", tableName: "RowActions"), "calendar", id: "schedule")
                    action(.move, Text("Move to Project", tableName: "RowActions"), "folder", id: "move")
                    action(.delete, Text("Delete", tableName: "TaskTrees"), "trash", id: "delete", role: .destructive)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    /// "3 selected", or "Select Tasks" while nothing is selected yet (entered from the "…" menu).
    private var title: String {
        count == 0
            ? String(localized: "Select Tasks", table: "PhoneSelection")
            : String(localized: "\(count) selected", table: "PhoneSelection")
    }

    private var done: some View {
        Button(action: onDone) {
            Text("Done", tableName: "PhoneSelection")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(isApplying)
        .accessibilityIdentifier("batch-done")
    }

    private func action(
        _ command: BulkCommand, _ title: Text, _ symbol: String, id: String, role: ButtonRole? = nil
    ) -> some View {
        Button(role: role) {
            onAction(command)
        } label: {
            Label {
                title
            } icon: {
                Image(systemName: symbol)
            }
            .labelStyle(.iconOnly)
            .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
        }
        .buttonStyle(.glass)
        .disabled(!commands.contains(command))
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer {
            Label {
                title
            } icon: {
                Image(systemName: symbol)
            }
        }
        .accessibilityIdentifier("batch-\(id)")
    }
}
#endif
