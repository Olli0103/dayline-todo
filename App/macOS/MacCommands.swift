#if os(macOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the menu commands can do in the key window. Each window publishes its own
/// (`focusedSceneValue`), so commands act on that window's selection. An action that
/// is `nil` can't be done right now and its menu item is disabled (or hidden, for
/// features that don't exist yet).
struct MacWindowCommands {
    /// Quick Add in the current context; `nil` until Quick Add exists (WP-12).
    var newTask: (() -> Void)?
    /// Quick Add starting with Ramble; `nil` while Ramble is unavailable.
    var newTaskWithRamble: (() -> Void)?
    var focusSearch: () -> Void
    var show: (SidebarItem) -> Void
    /// View › Show Completed of the selected project (#168); `nil` (item disabled) when no
    /// project is selected.
    var showsCompleted: Bool?
    var toggleShowsCompleted: () -> Void
    var isInspectorShown: Bool
    var toggleInspector: () -> Void
    /// Edit › Undo and Edit › Redo.
    var undo: MacUndoMenuState
    /// Runs Edit › Undo or Redo on the undo stack the item names (``MacUndoMenu/perform(_:)``).
    var performUndo: (MacUndoMenuState.Action) -> Void
    /// Actions on the selected task; `nil` without one.
    var selection: MacSelectionCommands?
    /// Actions on the project selected in the sidebar; `nil` without one, and under a sheet.
    var project: MacProjectCommands?
    /// Retries changes that failed to sync; `nil` when there are none.
    var retrySync: (() -> Void)?
    /// File › New Project… (issue #320).
    var newProject: () -> Void
    /// File › Labels…: the labels sheet (issue #320).
    var manageLabels: () -> Void
}

/// The Task menu's and the context menu's actions on the selection: one task, or several
/// selected with Shift- and Command-click (issue #194). With several, each action applies
/// to all of them as one Edit › Undo step (``TaskLists/completeAll(_:)`` and the other bulk
/// actions); the single-task commands (Skip, Edit Title, Pick Date…) are `nil` there.
struct MacSelectionCommands {
    /// Every task is completed: Complete reads Mark as Not Done.
    var isCompleted: Bool
    /// Every task is a skipped occurrence record (Search, issue #417): it reads Undo Skip.
    var isSkipped = false
    /// Complete (or Mark as Not Done) can be done; `false` disables it.
    var canToggleCompletion = true
    /// The project every task is in, for the check mark in Move to Project; `nil` when
    /// they are in different projects.
    var sharedProject: SharedValue<ProjectID?>?
    /// Where the task can be moved, in display order: not to a project the user may only
    /// view (``TaskLists/moveTargets``).
    var projectOptions: [ProjectRow]
    var toggleCompletion: () -> Void
    /// Skips the current occurrence of a repeating task (issue #221); `nil` for a task
    /// without one, and for several tasks.
    var skip: (() -> Void)?
    /// `nil` for several tasks.
    var editTitle: (() -> Void)?
    /// Task › Move Up and Move Down (⌥⌘↑ and ⌥⌘↓), where the list is ordered by hand (issue
    /// #390). Set for the Task menu's one task only: working it out reads the whole list,
    /// which is too much for every row (``TaskReorderActions/mac(_:in:projectRows:lists:)``).
    var reorder: TaskReorderActions?
    /// One task's Schedule items (Today, Tomorrow, Next Week, No Date); `nil` for several,
    /// which get ``applyWhen``.
    var schedule: ((ScheduleOption) -> Void)?
    /// Several tasks' Schedule items: the When picker's quick choices and No Date, for the
    /// open tasks; `nil` for one task, or when none is open.
    var applyWhen: ((WhenChoice) -> Void)?
    /// Schedule › Pick Date…: the inspector with its When popover open; `nil` for several.
    var pickDate: (() -> Void)?
    var move: (ProjectID?) -> Void
    /// Move to Project… (⇧⌘M): the sheet to pick the project with the keyboard.
    var pickProject: () -> Void
    /// The priority every task has: 1 (highest) to 4 (none); `nil` when they differ.
    var priority: Int?
    /// Task › Priority (⌥⌘1–⌥⌘4): sets the priority of the selection, one undo step.
    var setPriority: (Int) -> Void
    /// Task › Delete (⌘⌫) and the context menu's Delete: each task with its subtree, no
    /// confirmation, one undo step (issue #148). `nil` (disabled) when no task can be
    /// deleted here, and in the Task menu while a text field has the insertion point or a
    /// sheet is open, so ⌘⌫ still deletes text there (issue #422).
    var delete: (() -> Void)?

    /// The project the check mark in Move to Project is on, if any: `.some(nil)` is No
    /// Project.
    func isCurrentProject(_ projectID: ProjectID?) -> Bool {
        sharedProject.map { $0.value == projectID } ?? false
    }
}

/// The Project menu's actions on the project selected in the sidebar: those of its context
/// menu there (``StructureProjectMenu``). One that the user's role or the project's state does
/// not allow is `nil`, and its item is dimmed.
struct MacProjectCommands {
    var edit: (() -> Void)?
    var newSubproject: (() -> Void)?
    var sections: (() -> Void)?
    var move: ((ManualOrder.Step) -> Void)?
    var archive: (() -> Void)?
    /// An archived project's only action.
    var restore: (() -> Void)?
    var delete: (() -> Void)?
}

extension FocusedValues {
    /// The key window's commands.
    @Entry var macWindow: MacWindowCommands?
}

/// The Mac menu bar (docs/design.md, "Platform layouts › Mac": every command is in the
/// menu bar with its shortcut).
///
/// - File: New Task ⌘N (Quick Entry when no task window is in front), New Task with Ramble… ⌥⌘N
///   (only while Ramble is available), New Window ⇧⌘N, Quick Entry (the floating
///   panel, ``QuickEntryController``) and Show Quick Entry in Menu Bar (off by default).
///   New Project… and Labels… (issue #320) add a project and open the labels sheet.
/// - Edit: Undo ⌘Z and Redo ⇧⌘Z name the action ("Undo Complete"): every command is
///   registered with the window's `UndoManager` (``MacUndoRegistrar``), and the two
///   items take their titles from ``MacUndoMenu`` and act on the undo stack they name:
///   the window's task changes, or the typing of the text field with the keyboard,
///   whichever is newer (issue #403). In a window without tasks, such as the sign-in form
///   or Help, they undo typing (``MacUndoMenuItems``). Find… ⌘F focuses the toolbar's
///   search field. The system's Copy ⌘C and Delete act on the selected tasks while the list
///   has the keyboard.
/// - View: Inbox ⌘1, Today ⌘2, Upcoming ⌘3, Completed ⌘4, Show Completed ⇧⌘H (the
///   selected project's completed tasks, #168; dimmed without a project), Show/Hide
///   Inspector ⌥⌘I, and the system's sidebar toggle.
/// - Task: Complete ⌘↩ (or Mark as Not Done), Skip (a repeating task's current
///   occurrence, issue #221; also in the context menu), When… ⌘S (the When popover, WP-37b),
///   Schedule, Move to Project… ⇧⌘M (a sheet that works with the keyboard only),
///   Priority › Priority 1–3 and No Priority ⌥⌘1–⌥⌘4 (owner decision Q7, #116), Move Up
///   ⌥⌘↑ and Move Down ⌥⌘↓, Edit Title, Delete ⌘⌫ (with its subtree, issue #148; wherever
///   the keyboard focus is in the window, except in a text field, issue #422), Retry Sync.
///   None of them reaches the selection while Quick Add, a sheet or a popover is in front of
///   the list. The context menu keeps Move to Project as a submenu;
///   docs/help/mac-commands.md lists every command.
/// - Project: the selected project's context menu (``MacProjectCommands``). No shortcuts.
///
/// Several tasks (issue #194): Shift-click and Command-click select several rows, ⌘A
/// selects every row and Esc clears the selection. Complete, When…, Schedule, Move to
/// Project…, Priority and Delete then act on all of them, each as one Edit › Undo step;
/// Skip and Edit Title are for one task.
///
/// Space (complete) and Return (edit the title) act on the selected row while the task
/// list has focus; they are list keys rather than menu shortcuts, so they never take
/// a space or a Return away from a text field.
struct MacCommands: Commands {
    @FocusedValue(\.macWindow) private var window
    @Environment(\.openWindow) private var openWindow
    /// Quick Entry (WP-43). Created with the menus, at launch, so its optional menu bar
    /// item appears before any window does.
    private let quickEntry = QuickEntryController.shared
    @AppStorage(QuickEntryMenuBarItem.defaultsKey) private var showsQuickEntryInMenuBar = false

    var body: some Commands {
        SidebarCommands()

        CommandGroup(replacing: .newItem) {
            Button {
                // Without a task window in front (all are closed, or Help is), the task is
                // captured in Quick Entry.
                if let newTask = window?.newTask {
                    newTask()
                } else {
                    quickEntry.show(from: .menu)
                }
            } label: {
                Text("New Task", tableName: "Mac")
            }
            .keyboardShortcut("n")

            if let newTaskWithRamble = window?.newTaskWithRamble {
                Button(action: newTaskWithRamble) {
                    Text("New Task with Ramble…", tableName: "Mac")
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
            }

            Button {
                openWindow(id: MacWindow.id)
            } label: {
                Text("New Window", tableName: "Mac")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Divider()

            // Managing projects and labels (issue #320). No shortcut: ⌘N, ⌥⌘N and ⇧⌘N
            // are taken.
            Button {
                window?.newProject()
            } label: {
                Text("New Project…", tableName: "Structure")
            }
            .disabled(window == nil)

            Button {
                window?.manageLabels()
            } label: {
                Text("Labels…", tableName: "Structure")
            }
            .disabled(window == nil)

            Divider()

            Button {
                quickEntry.show(from: .menu)
            } label: {
                Text("Quick Entry", tableName: "QuickEntry")
            }

            Toggle(isOn: $showsQuickEntryInMenuBar) {
                Text("Show Quick Entry in Menu Bar", tableName: "QuickEntry")
            }

            Divider()
        }

        CommandGroup(replacing: .undoRedo) {
            MacUndoMenuItems()
        }

        CommandGroup(before: .textEditing) {
            Button {
                window?.focusSearch()
            } label: {
                Text("Find…", tableName: "Mac")
            }
            .keyboardShortcut("f")
            .disabled(window == nil)
        }

        CommandGroup(before: .sidebar) {
            Button {
                window?.show(.inbox)
            } label: {
                Text("Inbox", tableName: "Mac")
            }
            .keyboardShortcut("1")
            .disabled(window == nil)

            Button {
                window?.show(.today)
            } label: {
                Text("Today", tableName: "Mac")
            }
            .keyboardShortcut("2")
            .disabled(window == nil)

            Button {
                window?.show(.upcoming)
            } label: {
                Text("Upcoming", tableName: "Mac")
            }
            .keyboardShortcut("3")
            .disabled(window == nil)

            Button {
                window?.show(.completed)
            } label: {
                Text("Completed", tableName: "Mac")
            }
            .keyboardShortcut("4")
            .disabled(window == nil)

            Divider()

            // The selected project's completed tasks below its open ones (#168), as
            // Show Completed in Reminders.
            Toggle(
                isOn: Binding {
                    window?.showsCompleted == true
                } set: { _ in
                    window?.toggleShowsCompleted()
                }
            ) {
                Text("Show Completed", tableName: "Mac")
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(window?.showsCompleted == nil)

            Divider()

            Button {
                window?.toggleInspector()
            } label: {
                if window?.isInspectorShown == true {
                    Text("Hide Inspector", tableName: "Mac")
                } else {
                    Text("Show Inspector", tableName: "Mac")
                }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(window == nil)

            Divider()
        }

        CommandMenu(Text("Task", tableName: "Mac")) {
            let selection = window?.selection

            Button {
                selection?.toggleCompletion()
            } label: {
                if selection?.isSkipped == true {
                    Text("Undo Skip", tableName: "Mac")
                } else if selection?.isCompleted == true {
                    Text("Mark as Not Done", tableName: "Mac")
                } else {
                    Text("Complete", tableName: "Mac")
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(selection?.canToggleCompletion != true)

            Button {
                selection?.skip?()
            } label: {
                Text("Skip", tableName: "Mac")
            }
            .disabled(selection?.skip == nil)

            WhenMenuButton()  // When… ⌘S (WP-37b)

            Menu {
                if let selection {
                    MacScheduleMenuItems(selection: selection)
                }
            } label: {
                Text("Schedule", tableName: "Mac")
            }
            .disabled(selection?.schedule == nil && selection?.applyWhen == nil)

            Button {
                selection?.pickProject()
            } label: {
                Text("Move to Project…", tableName: "Mac")
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(selection == nil)

            Menu {
                if let selection {
                    MacPriorityMenuItems(selection: selection)
                }
            } label: {
                Text("Priority", tableName: "Mac")
            }
            .disabled(selection == nil)

            Divider()

            Button {
                selection?.reorder?.move(.up)
            } label: {
                Text("Move Up", tableName: "Ordering")
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(selection?.reorder?.canMoveUp != true)

            Button {
                selection?.reorder?.move(.down)
            } label: {
                Text("Move Down", tableName: "Ordering")
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(selection?.reorder?.canMoveDown != true)

            Divider()

            Button {
                selection?.editTitle?()
            } label: {
                Text("Edit Title", tableName: "Mac")
            }
            .disabled(selection?.editTitle == nil)

            Button {
                selection?.delete?()
            } label: {
                Text("Delete", tableName: "TaskTrees")
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(selection?.delete == nil)

            Divider()

            Button {
                window?.retrySync?()
            } label: {
                Text("Retry Sync", tableName: "Mac")
            }
            .disabled(window?.retrySync == nil)
        }

        CommandMenu(Text("Project", tableName: "Mac")) {
            MacProjectMenuItems(project: window?.project)
        }
    }
}

/// Edit › Undo and Redo: the key window's own (``MacWindowCommands/undo``), else the text
/// field's that has the keyboard, in a window without tasks. Without that fallback ⌘Z did
/// nothing in the sign-in form or in Help's search field. A view, so that it follows
/// ``MacUndoMenu/responder``.
struct MacUndoMenuItems: View {
    @FocusedValue(\.macWindow) private var window
    private let responder = MacUndoMenu.responder

    var body: some View {
        let undo = window?.undo ?? responder.state

        Button(undo.undoTitle) { perform(.undo) }
            .keyboardShortcut("z")
            .disabled(!undo.canUndo)

        Button(undo.redoTitle) { perform(.redo) }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!undo.canRedo)
    }

    private func perform(_ action: MacUndoMenuState.Action) {
        if let window {
            window.performUndo(action)
        } else {
            responder.perform(action)
        }
    }
}

/// The Project menu: the commands of the selected project's context menu in the sidebar,
/// dimmed where they don't apply. Restore takes Archive's place for an archived project.
private struct MacProjectMenuItems: View {
    let project: MacProjectCommands?

    var body: some View {
        item(Text("Edit…", tableName: "Structure"), project?.edit)
        item(Text("New Sub-project…", tableName: "Structure"), project?.newSubproject)
        item(Text("Sections…", tableName: "Structure"), project?.sections)
        Divider()
        item(Text("Move Up", tableName: "Structure"), project?.move.map { move in { move(.up) } })
        item(Text("Move Down", tableName: "Structure"), project?.move.map { move in { move(.down) } })
        Divider()
        if let restore = project?.restore {
            item(Text("Restore", tableName: "Structure"), restore)
        } else {
            item(Text("Archive…", tableName: "Structure"), project?.archive)
        }
        item(Text("Delete…", tableName: "Structure"), project?.delete)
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

/// Schedule › Today, Tomorrow, Next Week, Pick Date…, No Date for one task. For several
/// (issue #194) the When picker's quick choices (Today, This Evening, Tomorrow, Weekend,
/// Next Week, Someday) and No Date, applied to all open tasks as one undo step. Shared by
/// the Task menu and the list's context menu.
struct MacScheduleMenuItems: View {
    let selection: MacSelectionCommands

    var body: some View {
        if let schedule = selection.schedule {
            Button {
                schedule(.today)
            } label: {
                Text("Today", tableName: "Mac")
            }
            Button {
                schedule(.tomorrow)
            } label: {
                Text("Tomorrow", tableName: "Mac")
            }
            Button {
                schedule(.nextWeek)
            } label: {
                Text("Next Week", tableName: "Mac")
            }
            if let pickDate = selection.pickDate {
                Button(action: pickDate) {
                    Text("Pick Date…", tableName: "Mac")
                }
            }
            Divider()
            Button {
                schedule(.noDate)
            } label: {
                Text("No Date", tableName: "Mac")
            }
        } else if let applyWhen = selection.applyWhen {
            ForEach(WhenChoice.taskQuickChoices, id: \.self) { choice in
                Button {
                    applyWhen(choice)
                } label: {
                    choice.title
                }
            }
            Divider()
            Button {
                applyWhen(.noDate)
            } label: {
                WhenChoice.noDate.title
            }
        }
    }
}

/// Priority › Priority 1, 2, 3 and No Priority on ⌥⌘1–⌥⌘4 (owner decision Q7; ⌘1–⌘3
/// switch views), the current one checked (none when the selected tasks differ). "No Priority" is priority 4: the app names
/// only levels 1 to 3 (docs/design.md, "Priority").
struct MacPriorityMenuItems: View {
    let selection: MacSelectionCommands

    var body: some View {
        ForEach(1...TaskItem.defaultPriority, id: \.self) { level in
            Toggle(
                isOn: Binding {
                    selection.priority == level
                } set: { _ in
                    selection.setPriority(level)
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
    }
}

/// Move to Project › No Project and every project (sub-projects indented), the
/// current one checked (none when the selected tasks are in different projects). The list's context menu; the Task menu has Move to Project…
/// (⇧⌘M, ``MacMoveToProjectSheet``) instead.
struct MacMoveMenuItems: View {
    let selection: MacSelectionCommands

    var body: some View {
        Toggle(
            isOn: Binding {
                selection.isCurrentProject(nil)
            } set: { _ in
                selection.move(nil)
            }
        ) {
            Text("No Project", tableName: "Mac")
        }
        Divider()
        ForEach(selection.projectOptions) { row in
            Toggle(
                isOn: Binding {
                    selection.isCurrentProject(row.id)
                } set: { _ in
                    selection.move(row.id)
                }
            ) {
                Text(verbatim: String(repeating: "    ", count: min(row.depth, 4)) + row.project.name)
            }
        }
    }
}
#endif
