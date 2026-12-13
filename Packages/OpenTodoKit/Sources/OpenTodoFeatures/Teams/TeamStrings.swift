import Foundation

/// The keys of the app's `Teams` String Catalog (App/Shared/Teams/Teams.xcstrings, issue
/// #159): shared projects, roles and assignees on iPhone and Mac. The app writes them as
/// literals with `tableName: "Teams"`; `TeamStringsTests` (Linux) checks that the catalog
/// holds exactly these keys, each with English and German text. German follows the OpenTodo
/// web app's wording (upstream web/src/locales/de.json v1.15.0) where it has the text.
public enum TeamStrings {
    /// The catalog's table name.
    public static let table = "Teams"

    public static let localizationKeys = [
        // Assigned to me (owner decision Q3).
        "Assigned to me", "Nothing is assigned to you.",
        // Today's and Upcoming's menu (Q4).
        "Show tasks assigned to others",
        // A project the user may only view (Q6), and the people symbol of a shared one (Q5).
        "You can view this project", "Shared project",
        // An archived project, read-only until it is restored (issue #418).
        "This project is archived. Restore it in the OpenTodo web app to change it.",
        // The Assignee row, the member picker and the task rows (T3, T4).
        "Assignee", "Unassigned", "You", "Someone else",
        "In a personal project only you can be assigned.",
        "Owner", "Admin", "Editor", "Viewer",
        // A member with their role in the Mac's assignee menu: "Alex (Owner)".
        "%@ (%@)",
        // Undo, and the Mac's Edit › Undo name.
        "Assignee changed", "Assign",
        // Why a change was not made (the write-failure banner).
        "You can only view this project, so its tasks can't be changed.",
    ]
}
