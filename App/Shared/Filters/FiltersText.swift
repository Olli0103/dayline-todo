import OpenTodoFeatures
import SwiftUI

/// Texts of Filters & Labels, string table `Filters` (App/Shared/Filters/Filters.xcstrings).
/// The keys are listed in ``FiltersStrings/localizationKeys``, which a test checks against
/// the catalog.
enum FiltersText {
    static var title: Text { Text("Filters & Labels", tableName: "Filters") }

    /// A filter's name as a string, because the search field compares with it.
    static func name(of filter: TaskFilter, locale: Locale) -> String {
        let name: LocalizedStringResource =
            switch filter {
            case .overdue: LocalizedStringResource("Overdue", table: "Filters")
            case .dueToday: LocalizedStringResource("Due today", table: "Filters")
            case .highPriority: LocalizedStringResource("High priority", table: "Filters")
            case .unassigned: LocalizedStringResource("Unassigned", table: "Filters")
            }
        var localized = name
        localized.locale = locale
        return String(localized: localized)
    }

    static func symbol(of filter: TaskFilter) -> String {
        switch filter {
        case .overdue: "exclamationmark.circle"
        case .dueToday: "calendar"
        case .highPriority: "flag"
        case .unassigned: "person.crop.circle.badge.questionmark"
        }
    }

    /// Which tasks a filter lists.
    static func scope(of filter: TaskFilter) -> Text {
        switch filter {
        case .overdue:
            Text("Open tasks with a due date or deadline before today.", tableName: "Filters")
        case .dueToday:
            Text("Open tasks that are due today or whose deadline is today.", tableName: "Filters")
        case .highPriority:
            Text(
                "Open tasks with priority 1 or 2. Someday or later-starting tasks without a project may be missing.",
                tableName: "Filters")
        case .unassigned:
            Text("Open tasks in shared projects that nobody is assigned to.", tableName: "Filters")
        }
    }

    static var labelScope: Text {
        Text("Open tasks with this label, including those assigned to others.", tableName: "Filters")
    }

    static var othersHidden: Text {
        Text("Tasks assigned to others are hidden, as in Today.", tableName: "Filters")
    }

    /// The boundary of every filter and label: the chosen workspace, named where there is
    /// more than one, without archived projects.
    @MainActor
    static func boundary(_ lists: TaskLists) -> Text {
        if lists.workspaces.isVisible, let workspace = lists.workspaces.currentWorkspace {
            return Text("Workspace: \(workspace.name). Archived projects are not included.", tableName: "Filters")
        }
        return Text("Archived projects are not included.", tableName: "Filters")
    }

    static func openTasks(_ count: Int) -> Text {
        Text("\(count) open tasks", tableName: "Filters")
    }
}
