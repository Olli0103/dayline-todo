import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The label names every task row shows (docs/design.md, "Task row": labels as at most
/// two chips, then "+n"; the row cuts them, this gives all of them).
///
/// Follows ``Repository/labels()`` and resolves a task's ``TaskItem/labelIDs`` with
/// ``LabelLookup``: labels in list order `(position, id)`, each once; unknown and
/// deleted IDs are hidden, never shown raw (server-contract.md, "Labels").
@Observable
@MainActor
public final class LabelsModel {
    /// Every label that is not deleted, in list order.
    public private(set) var labels: [TaskLabel] = []
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false
    @ObservationIgnored private var lookup = LabelLookup.empty
    @ObservationIgnored private let repository: any Repository

    public init(repository: any Repository) {
        self.repository = repository
    }

    /// The names of `task`'s visible labels, in list order. Empty for a task without
    /// labels, and until the labels have loaded.
    public func names(for task: TaskItem) -> [String] {
        _ = labels  // Registers the dependency for observation.
        return lookup.labels(for: task).map(\.name)
    }

    /// Observes the labels until the calling task is cancelled.
    public func run() async {
        for await labels in repository.labels() {
            apply(labels)
        }
    }

    func apply(_ labels: [TaskLabel]) {
        lookup = LabelLookup(labels)
        self.labels = labels
        hasLoaded = true
    }
}
