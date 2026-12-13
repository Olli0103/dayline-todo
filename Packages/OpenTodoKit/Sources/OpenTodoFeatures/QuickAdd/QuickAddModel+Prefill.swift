import Foundation

extension QuickAddModel {
    /// Opens capture in `context` with `title` (trimmed) as the title: Search's
    /// "Add '…' as task", and any other place that already knows what the task is
    /// called.
    ///
    /// Quick Add never changes a draft behind the user's back: if an unsaved draft
    /// already has a title, it is kept and shown as it is, and `title` is not used. The
    /// context's project and due date apply as for ``present(in:from:)``. A blank
    /// `title` just opens capture.
    ///
    /// A prefilled title counts as an edit: it is stored with the draft, and closing
    /// asks "Discard this task?".
    /// - Parameter sourceID: The control that opened it, for the sheet's transition.
    public func present(in context: QuickAddContext, title: String, from sourceID: String? = nil) {
        present(in: context, from: sourceID)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, self.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        self.title = title
    }
}
