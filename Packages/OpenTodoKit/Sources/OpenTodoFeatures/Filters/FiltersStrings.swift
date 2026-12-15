import Foundation

/// The string table `Filters` (App/Shared/Filters/Filters.xcstrings): the Filters & Labels
/// destination. A test checks that the catalog holds English and German text for exactly
/// these keys.
public enum FiltersStrings {
    /// The catalog's table name.
    public static let table = "Filters"

    public static let localizationKeys = [
        "Filters & Labels",
        "Filters",
        "Labels",
        "Overdue",
        "Due today",
        "High priority",
        "Unassigned",
        "Open tasks with a due date or deadline before today.",
        "Open tasks that are due today or whose deadline is today.",
        "Open tasks with priority 1 or 2. Someday or later-starting tasks without a project may be missing.",
        "Open tasks in shared projects that nobody is assigned to.",
        "Open tasks with this label, including those assigned to others.",
        "Tasks assigned to others are hidden, as in Today.",
        "Archived projects are not included.",
        "Workspace: %@. Archived projects are not included.",
        "Counts and search use the copy on this device, even offline.",
        "Search filters and labels",
        "Search these tasks",
        "Clear Search",
        "Back to Filters & Labels",
        "Nothing matches “%@”",
        "Check the spelling or try another word.",
        "No open tasks",
        "No labels yet",
        "Label not available",
        "It may have been deleted on another device.",
        "Actions for %@",
        "Open",
        "Complete",
        "%lld open tasks",
    ]
}
