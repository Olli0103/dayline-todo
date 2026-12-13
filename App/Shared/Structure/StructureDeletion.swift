import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A project, section or label waiting for the delete confirmation (issue #320).
enum StructureDeletion: Identifiable, Hashable {
    case project(Project)
    case section(ProjectSection)
    case label(TaskLabel)

    var id: String {
        switch self {
        case let .project(project): "project-" + project.id.rawValue
        case let .section(section): "section-" + section.id.rawValue
        case let .label(label): "label-" + label.id.rawValue
        }
    }
}

extension View {
    /// Asks before deleting what `pending` holds and deletes it with Undo, as the web app
    /// asks (upstream web/src/app/menus/projectMenu.tsx, Sections.tsx and LabelsView.tsx
    /// v1.15.0). A refusal is shown in an alert. `onDeleted` runs after a deletion that was
    /// made, with what was deleted.
    func structureDeletion(
        _ pending: Binding<StructureDeletion?>, structure: StructureModel,
        onDeleted: @escaping (StructureDeletion) -> Void = { _ in }
    ) -> some View {
        modifier(StructureDeletionModifier(pending: pending, structure: structure, onDeleted: onDeleted))
    }

    /// Shows why a structure change was not made, while `failure` holds one.
    func structureFailureAlert(_ failure: Binding<StructureFailure?>) -> some View {
        alert(
            Text("Couldn't Make the Change", tableName: "Structure"),
            isPresented: Binding(get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } }),
            presenting: failure.wrappedValue
        ) { _ in
            Button(role: .cancel) {
                failure.wrappedValue = nil
            } label: {
                Text("OK", tableName: "Structure")
            }
        } message: { failure in
            Text(verbatim: StructureText.failure(failure))
        }
    }
}

/// Implements `View.structureDeletion(_:structure:onDeleted:)`.
private struct StructureDeletionModifier: ViewModifier {
    @Binding var pending: StructureDeletion?
    let structure: StructureModel
    let onDeleted: (StructureDeletion) -> Void
    @State private var failure: StructureFailure?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                title,
                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible,
                presenting: pending
            ) { deletion in
                Button(role: .destructive) {
                    delete(deletion)
                } label: {
                    switch deletion {
                    case .project: Text("Delete Project", tableName: "Structure")
                    case .section: Text("Delete Section", tableName: "Structure")
                    case .label: Text("Delete Label", tableName: "Structure")
                    }
                }
                .accessibilityIdentifier("structure-delete-confirm")
                Button(role: .cancel) {
                    pending = nil
                } label: {
                    Text("Cancel", tableName: "Structure")
                }
            } message: { deletion in
                switch deletion {
                case let .project(project) where structure.rights(of: project.id).isShared:
                    // Issue #334: as the web app asks its owner (upstream
                    // web/src/app/menus/projectMenu.tsx v1.15.0).
                    Text(
                        "It is deleted for every member. Copies of its open tasks go to your Inbox, and its sub-projects move up a level.",
                        tableName: "Structure")
                case .project:
                    // The app's own Trash restores it (issue #393).
                    Text(
                        "It moves to the Trash with its tasks, and its sub-projects move up a level. You can restore it from the Trash.",
                        tableName: "Structure")
                case .section:
                    Text("Its open tasks stay in the project, under No section.", tableName: "Structure")
                case .label:
                    Text("It is taken off every task that carries it.", tableName: "Structure")
                }
            }
            .structureFailureAlert($failure)
    }

    private var title: Text {
        switch pending {
        case let .project(project)?: Text("Delete “\(project.name)”?", tableName: "Structure")
        case let .section(section)?: Text("Delete section “\(section.name)”?", tableName: "Structure")
        case let .label(label)?: Text("Delete label “\(label.name)”?", tableName: "Structure")
        case nil: Text(verbatim: "")
        }
    }

    private func delete(_ deletion: StructureDeletion) {
        pending = nil
        Task {
            let refusal: StructureFailure?
            switch deletion {
            case let .project(project): refusal = await structure.deleteProject(project)
            case let .section(section): refusal = await structure.deleteSection(section)
            case let .label(label): refusal = await structure.deleteLabel(label)
            }
            failure = refusal
            if refusal == nil { onDeleted(deletion) }
        }
    }
}
