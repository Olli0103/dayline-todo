import CoreTransferable
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UniformTypeIdentifiers

/// A task being dragged (issue #336), or on the Mac all selected ones: only their IDs and
/// their owner. The drop reads the tasks as they are stored then
/// (``TaskLists/droppedTask(_:)``, ``TaskLists/droppedTasks(_:)``), so a drag that outlives
/// a sync acts on the current tasks.
///
/// The owner (issue #54) is whose data the task is in. A drop into a window of another
/// owner, or of tasks of several owners, does nothing: the ID is never looked up in data
/// where another task can have it. A drag from a build without the owner does not decode.
///
/// Its type is this app's own (`<bundle id>.task`, declared in Config/OpenTodo-Info.plist),
/// so a task dragged out of the app is nothing other apps take, and text or files dragged
/// in are nothing the lists take. Not `Identifiable`: SwiftUI's `draggable(_:)` for
/// identifiable items is newer than the app's systems.
struct TaskDragItem: Codable, Hashable, Sendable, Transferable {
    let owner: RouteOwner
    /// In the order the list shows them.
    let taskIDs: [String]

    init(_ task: TaskItem, owner: RouteOwner) {
        self.init([task], owner: owner)
    }

    init(_ tasks: [TaskItem], owner: RouteOwner) {
        self.owner = owner
        taskIDs = tasks.map(\.id.rawValue)
    }

    var refs: [TaskRef] { taskIDs.map { TaskRef(TaskID($0), owner: owner) } }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .openTodoTask)
    }
}

extension UTType {
    /// A task of this app being dragged: `<bundle id>.task`, as Config/OpenTodo-Info.plist
    /// exports it (`$(PRODUCT_BUNDLE_IDENTIFIER).task`).
    static var openTodoTask: UTType {
        UTType(exportedAs: (Bundle.main.bundleIdentifier ?? "com.example.opentodo") + ".task")
    }
}

extension TaskLists {
    /// Runs `drop` with the first dragged task that is still stored, open and movable; a
    /// drop of anything else, or of tasks that are not all this window's owner's (issue
    /// #54), does nothing. Nonisolated: SwiftUI's drop actions are not
    /// main-actor closures, so the work hops to the main actor here.
    nonisolated func performDrop(_ items: [TaskDragItem], _ drop: @escaping @MainActor (TaskItem) async -> Void) {
        let refs = items.flatMap(\.refs)
        Task { @MainActor in
            guard let task = await self.droppedTask(refs) else { return }
            await drop(task)
        }
    }

    /// ``performDrop(_:_:)`` for every dragged task that is still stored, open and movable:
    /// the Mac's selection.
    nonisolated func performDropOfAll(
        _ items: [TaskDragItem], _ drop: @escaping @MainActor ([TaskItem]) async -> Void
    ) {
        let refs = items.flatMap(\.refs)
        Task { @MainActor in
            let tasks = await self.droppedTasks(refs)
            guard !tasks.isEmpty else { return }
            await drop(tasks)
        }
    }
}

extension View {
    /// Takes a dragged task (issue #336): a project or the Inbox in a sidebar, a section
    /// header, a day of Upcoming. `drop` gets the task as stored now.
    func taskDropDestination(
        lists: TaskLists, isEnabled: Bool = true, _ drop: @escaping @MainActor (TaskItem) async -> Void
    ) -> some View {
        dropDestination(for: TaskDragItem.self, isEnabled: isEnabled) { (items: [TaskDragItem], _: DropSession) in
            lists.performDrop(items, drop)
        }
    }
}

extension DynamicViewContent {
    /// Takes a dragged task between the rows (issue #336): `drop` gets the task as stored
    /// now and the index among the rows as shown where it goes.
    func taskInsertDestination(
        lists: TaskLists, _ drop: @escaping @MainActor (TaskItem, Int) async -> Void
    ) -> some DynamicViewContent {
        dropDestination(for: TaskDragItem.self) { (items: [TaskDragItem], index: Int) in
            lists.performDrop(items) { task in await drop(task, index) }
        }
    }
}

#if os(macOS)
extension View {
    /// ``taskDropDestination(lists:isEnabled:_:)`` for every dragged task: the Mac drags the
    /// whole selection. `drop` gets the tasks as stored now, in list order.
    func tasksDropDestination(
        lists: TaskLists, isEnabled: Bool = true, _ drop: @escaping @MainActor ([TaskItem]) async -> Void
    ) -> some View {
        dropDestination(for: TaskDragItem.self, isEnabled: isEnabled) { (items: [TaskDragItem], _: DropSession) in
            lists.performDropOfAll(items, drop)
        }
    }
}

extension DynamicViewContent {
    /// ``taskInsertDestination(lists:_:)`` for every dragged task.
    func tasksInsertDestination(
        lists: TaskLists, _ drop: @escaping @MainActor ([TaskItem], Int) async -> Void
    ) -> some DynamicViewContent {
        dropDestination(for: TaskDragItem.self) { (items: [TaskDragItem], index: Int) in
            lists.performDropOfAll(items) { tasks in await drop(tasks, index) }
        }
    }
}
#endif
