#if os(macOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Opens the When popover for the key window's selected tasks: the window's own popover
/// (``WhenPresenter``, one per window) and the tasks it plans. A value of comparable inputs
/// rather than a closure, so Task › When… is built again only when the selection changes,
/// not with every update of the window.
struct WhenCommand: Equatable {
    let presenter: WhenPresenter
    /// The tasks to plan, the first one's row the popover points at; never empty.
    let tasks: [TaskItem]

    static func == (lhs: WhenCommand, rhs: WhenCommand) -> Bool {
        lhs.presenter === rhs.presenter && lhs.tasks == rhs.tasks
    }

    /// Opens the popover, unless a sheet, a popover or Quick Entry is in front of the list.
    @MainActor
    func open() {
        guard let first = tasks.first else { return }
        MacSelectionKeys.perform { presenter.present(tasks, anchor: .task(first.id)) }
    }
}

extension FocusedValues {
    /// Published by ``WhenPickerHost`` while a task is selected.
    @Entry var whenCommand: WhenCommand?
}

/// Task › When… ⌘S (docs/ux-concept.md §3.3): opens the When popover for the selected
/// task. In the popover ↓ moves from Today to Tomorrow and Return applies it, so
/// ⌘S ↓ ↩ reschedules to tomorrow. Disabled without a selection.
struct WhenMenuButton: View {
    @FocusedValue(\.whenCommand) private var command

    var body: some View {
        Button {
            command?.open()
        } label: {
            Text("When…", tableName: "When")
        }
        .keyboardShortcut("s")
        .disabled(command == nil)
    }
}
#endif
