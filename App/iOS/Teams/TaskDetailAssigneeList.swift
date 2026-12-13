#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The member picker of the task detail's Assignee row (issue #159, T4): Unassigned, You,
/// then the other members of the task's shared project with their role. In a personal
/// project only You, with a note why. A choice saves at once with undo and goes back;
/// the server checks it, and a refusal (`not_a_member`) shows on the task with the
/// server's assignee.
struct TaskDetailAssigneeList: View {
    let model: TaskDetailModel

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let assignment = model.assignment {
                Section {
                    AssigneeChoices(assignment: assignment, me: model.team?.team.me) { user in
                        Task { await model.assign(to: user) }
                        dismiss()
                    }
                } footer: {
                    if !model.isInSharedProject {
                        TeamText.personalScope
                    }
                }
            }
        }
        .navigationTitle(TeamText.assignee)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("task-detail-assignee-list")
    }
}
#endif
