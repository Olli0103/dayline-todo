import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// "Complete the parent too?" (issue #148): after a list screen completed the last open
/// subtask of a parent, the lists offer to complete the parent as well, with **Complete**
/// and **Keep Open**. The parent is never completed automatically: "Completing the last
/// open subtask SHALL NOT complete the parent; list screens offer it without a dialog"
/// (upstream openspec/specs/subtasks/spec.md v1.15.0, docs/server-contract.md "Nesting and
/// sections").
///
/// - Only completions from the lists and row actions make an offer
///   (``UndoCoordinator/onCompletedFromList``); the task detail's checklist shows the parent
///   right there and makes none.
/// - The offer needs an open parent that is not a repeating series (completing one only
///   moves it to its next date, ``UnsupportedWrite/recurringCompletion``), and the subtask among its subtasks
///   (``Repository/subtasks(of:)``, so not an orphan in another project), all of which are
///   completed now. A repeating subtask counts only when its series ended: completing
///   its occurrence moves it to its next date (issue #221), and it stays open.
/// - It goes away when the parent is completed, deleted or gone elsewhere, when one of the
///   parent's subtasks is open again (Undo of the completion, or a reopen anywhere), when
///   the subtask leaves the parent, and with Complete or Keep Open. A newer offer replaces
///   it.
/// - Complete completes the parent like any completion from a list (one undo step, with
///   the cascade of ``UndoCoordinator/complete(_:at:playsFeedback:)``); when that was the
///   last open subtask of its own parent, the next offer follows.
@Observable
@MainActor
public final class ParentCompletionOffer {
    /// One offer: complete `parent` too.
    public struct Offer: Identifiable, Hashable, Sendable {
        /// The parent, as last seen.
        public var parent: TaskItem
        /// The subtask whose completion made the offer.
        public var subtaskID: TaskID

        public init(parent: TaskItem, subtaskID: TaskID) {
            self.parent = parent
            self.subtaskID = subtaskID
        }

        public var id: TaskID { parent.id }
    }

    /// The current offer; `nil` when there is none.
    public private(set) var offer: Offer?

    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let undo: UndoCoordinator
    @ObservationIgnored private let now: @Sendable () -> Date
    /// Follows the parent and its subtasks while there is an offer.
    @ObservationIgnored private var follower: Task<Void, Never>?

    public init(repository: any Repository, undo: UndoCoordinator, now: @escaping @Sendable () -> Date = { Date() }) {
        self.repository = repository
        self.undo = undo
        self.now = now
    }

    // Released while it makes an offer: the follower ends with it.
    deinit { follower?.cancel() }

    /// Called after `subtask` was completed from a list. Offers to complete its parent when
    /// that was the parent's last open subtask; otherwise leaves the current offer.
    public func subtaskCompleted(_ subtask: TaskItem) async {
        guard let parentID = subtask.parentID,
            let parent = try? await repository.currentTask(parentID),
            !parent.isCompleted,
            parent.unsupportedWrite(for: .complete(parent, at: now())) == nil,
            let subtasks = try? await repository.currentSubtasks(of: parentID),
            subtasks.contains(where: { $0.id == subtask.id }),
            subtasks.allSatisfy({ $0.isCompleted || ($0.id == subtask.id && !$0.isRecurring) })
        else { return }
        show(Offer(parent: parent, subtaskID: subtask.id))
    }

    /// Completes the offered parent ("Complete"), with the list's completion haptic.
    /// - Returns: `true` when the completion was stored.
    @discardableResult
    public func complete() async -> Bool {
        guard let parent = offer?.parent else { return false }
        withdraw()
        let stored = await undo.complete(parent, at: now(), playsFeedback: true)
        if stored { await subtaskCompleted(parent) }
        return stored
    }

    /// Leaves the parent open ("Keep Open").
    public func keepOpen() {
        withdraw()
    }

    // MARK: - Private

    /// Shows `new` and follows its parent and subtasks until the offer goes.
    ///
    /// The repository's streams never finish, so the loops hold the model weakly and take it
    /// only for the value they handle (VC-1). A strong reference across the loops would keep
    /// the model, and the reads of the parent and its subtasks, alive after the lists that
    /// own it are gone: the follower is the model's own task, so it would be a cycle.
    private func show(_ new: Offer) {
        follower?.cancel()
        offer = new
        let parents = repository.task(new.parent.id)
        let subtasks = repository.subtasks(of: new.parent.id)
        follower = Task { [weak self] in
            await withDiscardingTaskGroup { group in
                group.addTask { [weak self] in
                    for await parent in parents {
                        guard let self, await self.followParent(parent, of: new) else { return }
                    }
                }
                group.addTask { [weak self] in
                    for await subtasks in subtasks {
                        guard let self, await self.followSubtasks(subtasks, of: new) else { return }
                    }
                }
            }
        }
    }

    /// Withdraws `offer` when its parent is completed or gone; keeps its title current.
    /// - Returns: `false` when there is nothing more to follow.
    private func followParent(_ parent: TaskItem?, of offer: Offer) -> Bool {
        guard self.offer?.id == offer.id else { return false }
        guard let parent, !parent.isCompleted else {
            withdraw()
            return false
        }
        self.offer?.parent = parent
        return true
    }

    /// Withdraws `offer` when a subtask of its parent is open again, or its subtask left.
    /// - Returns: `false` when there is nothing more to follow.
    private func followSubtasks(_ subtasks: [TaskItem], of offer: Offer) -> Bool {
        guard self.offer?.id == offer.id else { return false }
        let reopened = subtasks.contains { !$0.isCompleted }
        if reopened || !subtasks.contains(where: { $0.id == offer.subtaskID }) {
            withdraw()
            return false
        }
        return true
    }

    private func withdraw() {
        offer = nil
        follower?.cancel()
        follower = nil
    }
}

/// The strings of the task-tree actions (issue #148): the Delete action and its undo
/// texts, and ``ParentCompletionOffer``.
public enum TaskTreeStrings {
    /// The keys of the app's `TaskTrees` String Catalog (App/Shared/TaskTrees), which a
    /// Linux test compares with the catalog.
    public static let localizationKeys = [
        "Delete", "Deleted: %@", "Complete “%@” too?", "All its subtasks are done.", "Complete", "Keep Open",
    ]
}
