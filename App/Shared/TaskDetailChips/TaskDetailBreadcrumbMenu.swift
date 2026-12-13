import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// "Project › Section ▾" above the task's title (issue #318): where the task is, and the
/// menu that moves it, with the project and section pickers. A choice saves at once and
/// is undoable. "Inbox" without a project; the section only where the project has
/// sections (``TaskDetailSection``).
struct TaskDetailBreadcrumbMenu: View {
    let task: TaskItem
    let breadcrumb: TaskDetailBreadcrumb
    /// The project's sections; `nil` where there is no Section picker.
    let section: TaskDetailSection?
    let projectOptions: [ProjectRow]
    let model: TaskDetailModel

    var body: some View {
        let model = model
        Menu {
            Picker(selection: Binding(get: { task.projectID }, set: { id in Task { await model.moveToProject(id) } })) {
                Text("Inbox", tableName: "TaskDetail")
                    .tag(ProjectID?.none)
                ForEach(projectOptions) { row in
                    Text(verbatim: String(repeating: "  ", count: min(row.depth, 4)) + row.project.name)
                        .tag(ProjectID?.some(row.id))
                }
            } label: {
                Text("Project", tableName: "TaskDetail")
            }
            .pickerStyle(.inline)
            .accessibilityIdentifier("task-detail-project-picker")
            if let section {
                Picker(
                    selection: Binding(
                        get: { section.current?.id }, set: { id in Task { await model.moveToSection(id) } })
                ) {
                    Text("No Section", tableName: "TaskDetail")
                        .tag(SectionID?.none)
                    ForEach(section.options) { option in
                        Text(verbatim: option.name)
                            .tag(SectionID?.some(option.id))
                    }
                } label: {
                    Text("Section", tableName: "TaskDetail")
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("task-detail-section-picker")
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: breadcrumb.hasProject ? "rectangle.stack" : "tray")
                    .foregroundStyle(.indigo)
                Text(verbatim: path)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .foregroundStyle(.secondaryText)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Project", tableName: "TaskDetail"))
        .accessibilityValue(Text(verbatim: spokenPath))
        // Voice Control: the path as shown ("Work › Reports"), then "Project" (issue #413).
        .accessibilityInputLabels([Text(verbatim: path), Text("Project", tableName: "TaskDetail")])
        .accessibilityHint(Text("Moves the task to another project or section", tableName: "TaskDetail"))
        .accessibilityIdentifier("task-detail-project")
    }

    @Environment(\.locale) private var locale

    /// The project's name; "Inbox" without one, "Project" for one that hasn't arrived yet.
    private var projectName: String {
        if let name = breadcrumb.projectName { return name }
        return breadcrumb.hasProject
            ? String(localized: "Project", table: "TaskDetail", locale: locale)
            : String(localized: "Inbox", table: "TaskDetail", locale: locale)
    }

    /// "Work › Errands", "Work", "Inbox".
    private var path: String {
        [projectName, breadcrumb.sectionName].compactMap { $0 }.joined(separator: " › ")
    }

    /// "Work, Errands": VoiceOver doesn't read "›".
    private var spokenPath: String {
        [projectName, breadcrumb.sectionName].compactMap { $0 }.joined(separator: ", ")
    }
}
