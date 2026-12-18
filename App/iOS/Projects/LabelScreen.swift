#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// One label: the open tasks carrying it, in list order, as the shared task rows with
/// their projects and their other labels (the title names this one). Pushed from the
/// Projects tab (`ListRoute.label`); its scroll position is kept like every list's
/// (`ListKey.label`).
struct LabelScreen: View {
    let lists: TaskLists
    @Binding var scrollAnchor: String?
    @State private var model: LabelTasksModel

    init(lists: TaskLists, labelID: LabelID, scrollAnchor: Binding<String?>) {
        self.lists = lists
        _scrollAnchor = scrollAnchor
        _model = State(initialValue: lists.labelTasksModel(labelID))
    }

    var body: some View {
        Group {
            if model.isMissing {
                ContentUnavailableView {
                    Label {
                        Text("Label not available", tableName: "Projects")
                    } icon: {
                        Image(systemName: "tag.slash")
                    }
                } description: {
                    Text("It may have been deleted on another device.", tableName: "Projects")
                }
            } else {
                TaskListScaffold(
                    phase: model.phase,
                    status: lists.status,
                    rowIDs: model.tasks.map(\.id.rawValue),
                    scrollAnchor: $scrollAnchor
                ) {
                    ContentUnavailableView {
                        Label {
                            Text("No open tasks", tableName: "Projects")
                        } icon: {
                            Image(systemName: "tag")
                        }
                    } description: {
                        Text("Open tasks with this label show up here.", tableName: "Projects")
                    }
                } rows: {
                    Section {
                        ForEach(model.tasks) { task in
                            let project = task.projectID.flatMap { lists.projects.project($0) }
                            TaskListRow(
                                task: task,
                                projectName: project?.name,
                                projectColor: project?.color,
                                labelNames: otherLabelNames(of: task),
                                onToggleCompletion: { await model.toggleCompletion(of: task) },
                                onRetrySync: { await lists.status.retryFailedChanges() }
                            )
                        }
                    } header: {
                        if let label = model.label {
                            // The full name, wrapped, with the tag in the label's colour.
                            Label {
                                Text(labelName: label.name)
                                    .font(.title2.bold())
                                    .foregroundStyle(Color.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "tag.fill")
                                    .font(.title3)
                                    .foregroundStyle(UserColorStyle(label.color))
                                    .accessibilityHidden(true)
                            }
                            .textCase(nil)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("label-screen-title")
                        }
                    }
                }
            }
        }
        .navigationTitle(model.label.map { Text(verbatim: StructureNamePresentation.text(.label, $0.name)) } ?? Text("Label", tableName: "Projects"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.run() }
    }

    /// The names of `task`'s labels other than this screen's, whose title already names
    /// it (a row shows only what its list does not say).
    private func otherLabelNames(of task: TaskItem) -> [String] {
        var others = task
        others.labelIDs.removeAll { $0 == model.labelID }
        return lists.labels.names(for: others)
    }
}

#Preview("Label") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    NavigationStack {
        LabelScreen(lists: lists, labelID: "fixture-en-label-errands", scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
}
#endif
