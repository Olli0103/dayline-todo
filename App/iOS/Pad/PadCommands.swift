#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the menu bar can do in the window in use. An action that is `nil` can't be done right
/// now and its menu item is disabled.
struct PadWindowCommands {
    var newTask: (() -> Void)?
    var find: (() -> Void)?
    var show: ((WideSidebarItem) -> Void)?
    /// Closes the task beside its list.
    var closeTask: (() -> Void)?
    /// Actions on the open task; `nil` without one.
    var task: PadTaskCommands?
}

/// The Task menu's actions on the open task (``OpenTaskActions``).
struct PadTaskCommands {
    /// Complete reads Mark as Not Done.
    var isCompleted: Bool
    var isSkipped: Bool
    /// 1 (highest) to 4 (none).
    var priority: Int
    var toggleCompletion: (() -> Void)?
    var skip: (() -> Void)?
    var when: (() -> Void)?
    var move: (() -> Void)?
    var setPriority: ((Int) -> Void)?
    var editTitle: (() -> Void)?
    var openInWindow: (() -> Void)?
    var delete: (() -> Void)?
}

extension FocusedValues {
    /// The commands of the window in use.
    @Entry var padWindow: PadWindowCommands?
}

/// The menu bar of iPadOS, and the list of shortcuts that appears while ⌘ is held. The
/// shortcuts are the Mac's (`MacCommands`); docs/help/ipad-keyboard.md lists them.
///
/// Undo and Redo are the system's: every change is registered with the window's
/// `UndoManager` (``NativeUndoRegistrar``).
struct PadCommands: Commands {
    /// Windows and their menu bar are the iPad's. An iPhone keeps the shell's own ⌘N and ⌘Z.
    static var isAvailable: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @FocusedValue(\.padWindow) private var window
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        SidebarCommands()

        CommandGroup(replacing: .newItem) {
            item(Text("New Task", tableName: "Mac"), window?.newTask)
                .keyboardShortcut("n")

            Button {
                openWindow(id: AppWindow.main)
            } label: {
                Text("New Window", tableName: "Mac")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .textEditing) {
            item(Text("Find…", tableName: "Mac"), window?.find)
                .keyboardShortcut("f")
        }

        CommandGroup(before: .sidebar) {
            list(Text("Inbox", tableName: "Mac"), .inbox)
                .keyboardShortcut("1")
            list(Text("Today", tableName: "Mac"), .today)
                .keyboardShortcut("2")
            list(Text("Upcoming", tableName: "Mac"), .upcoming)
                .keyboardShortcut("3")
            list(Text("Completed", tableName: "Mac"), .completed)
                .keyboardShortcut("4")
            list(Text("Projects", tableName: "Mac"), .projects)
                .keyboardShortcut("5")

            Divider()

            item(Text("Close Task", tableName: "Pad"), window?.closeTask)
                .keyboardShortcut("i", modifiers: [.command, .option])

            Divider()
        }

        CommandMenu(Text("Task", tableName: "Mac")) {
            PadTaskMenu(task: window?.task)
        }
    }

    private func item(_ title: Text, _ action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            title
        }
        .disabled(action == nil)
    }

    private func list(_ title: Text, _ list: WideSidebarItem) -> some View {
        item(title, window?.show.map { show in { show(list) } })
    }
}

/// The Task menu's items.
private struct PadTaskMenu: View {
    let task: PadTaskCommands?

    var body: some View {
        item(completeTitle, task?.toggleCompletion)
            .keyboardShortcut(.return, modifiers: .command)
        item(Text("Skip", tableName: "Mac"), task?.skip)

        Divider()

        item(Text("When…", tableName: "When"), task?.when)
            .keyboardShortcut("s")
        item(Text("Move to Project…", tableName: "Mac"), task?.move)
            .keyboardShortcut("m", modifiers: [.command, .shift])
        Menu {
            ForEach(1...TaskItem.defaultPriority, id: \.self) { level in
                Toggle(
                    isOn: Binding {
                        task?.priority == level
                    } set: { _ in
                        task?.setPriority?(level)
                    }
                ) {
                    if level == TaskItem.defaultPriority {
                        Text("No Priority", tableName: "Mac")
                    } else {
                        Text("Priority \(level)", tableName: "Mac")
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(level))), modifiers: [.command, .option])
            }
        } label: {
            Text("Priority", tableName: "Mac")
        }
        .disabled(task?.setPriority == nil)
        item(Text("Edit Title", tableName: "Mac"), task?.editTitle)

        Divider()

        item(Text("Open in New Window", tableName: "Pad"), task?.openInWindow)

        Divider()

        Button(role: .destructive) {
            task?.delete?()
        } label: {
            Text("Delete", tableName: "TaskTrees")
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(task?.delete == nil)
    }

    private var completeTitle: Text {
        if task?.isSkipped == true { return Text("Undo Skip", tableName: "Mac") }
        if task?.isCompleted == true { return Text("Mark as Not Done", tableName: "Mac") }
        return Text("Complete", tableName: "Mac")
    }

    private func item(_ title: Text, _ action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            title
        }
        .disabled(action == nil)
    }
}
#endif
