import CoreTransferable
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UniformTypeIdentifiers

/// A task being dragged (issue #336): only its ID. The drop reads the task as it is stored
/// then (``TaskLists/storedTask(_:)``), so a drag that outlives a sync acts on the current
/// task.
///
/// Its type is this app's own (`<bundle id>.task`, declared in Config/OpenTodo-Info.plist),
/// so a task dragged out of the app is nothing other apps take, and text or files dragged
/// in are nothing the lists take. Not `Identifiable`: SwiftUI's `draggable(_:)` for
/// identifiable items is newer than the app's systems.
struct TaskDragItem: Codable, Hashable, Sendable, Transferable {
    let taskID: String

    init(_ task: TaskItem) {
        taskID = task.id.rawValue
    }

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
    /// drop of anything else does nothing. Nonisolated: SwiftUI's drop actions are not
    /// main-actor closures, so the work hops to the main actor here.
    nonisolated func performDrop(_ items: [TaskDragItem], _ drop: @escaping @MainActor (TaskItem) async -> Void) {
        guard let id = items.first?.taskID else { return }
        Task { @MainActor in
            guard let task = await self.storedTask(TaskID(id)), self.canMove(task) else { return }
            await drop(task)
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
