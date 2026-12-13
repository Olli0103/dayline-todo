#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Assigned to me (issue #159, owner decision Q3): the open tasks assigned to the user,
/// from every project of the chosen workspace and the Inbox, by due date, then priority
/// (``AssignedModel``). Pushed from the Projects tab.
struct AssignedScreen: View {
    let lists: TaskLists
    @Binding var scrollAnchor: String?

    private var model: AssignedModel { lists.assigned }

    var body: some View {
        TaskListScaffold(
            phase: model.phase,
            status: lists.status,
            rowIDs: model.tasks.map(\.id.rawValue),
            scrollAnchor: $scrollAnchor
        ) {
            ContentUnavailableView {
                Label {
                    TeamText.assignedToMe
                } icon: {
                    Image(systemName: "person.crop.circle")
                }
            } description: {
                TeamText.nothingAssigned
            }
        } rows: {
            ForEach(model.tasks) { task in
                let project = task.projectID.flatMap { lists.projects.project($0) }
                TaskListRow(
                    task: task,
                    projectName: project?.name,
                    projectColor: project?.color,
                    labelNames: lists.labels.names(for: task),
                    onToggleCompletion: { await model.toggleCompletion(of: task) },
                    onRetrySync: { await lists.status.retryFailedChanges() }
                )
            }
        }
        .navigationTitle(TeamText.assignedToMe)
        // Inline, as a label's list pushed from the same tab: a large "Assigned to me"
        // is cut off at the largest text sizes.
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("Assigned to me") {
    let lists = TaskLists(repository: FixtureScenario.team.makeRepository())
    NavigationStack {
        AssignedScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .environment(\.teamModel, lists.team)
    .task { await lists.run() }
}
#endif
