import OpenTodoModel

/// The accessibility identifiers of Filters & Labels, the same on iPhone and Mac unless noted.
/// UI tests find the screen's parts by them; task rows are `task-row-<id>`, as in every list.
public enum FiltersIdentifiers {
    public static let overview = "filters-overview"
    public static let taskList = "filters-task-list"
    /// The line that says which tasks are shown.
    public static let scope = "filters-scope"
    public static let back = "filters-back"
    public static let newLabel = "filters-new-label"
    /// The actions of the label that is open.
    public static let openLabelActions = "filters-open-label-actions"
    public static let noLabels = "filters-no-labels"
    public static let empty = "filters-empty"
    public static let noResults = "filters-no-results"
    public static let labelMissing = "filters-label-missing"
    /// Mac only; the iPhone has the navigation bar's title and the system search field.
    public static let title = "filters-title"
    public static let search = "filters-search"
    public static let clearSearch = "filters-search-clear"

    public static let all = [
        overview, taskList, scope, back, newLabel, openLabelActions, noLabels, empty, noResults, labelMissing, title,
        search, clearSearch,
    ]

    public static func filter(_ filter: TaskFilter) -> String { "filters-filter-\(filter.rawValue)" }
    public static func label(_ id: LabelID) -> String { "filters-label-\(id.rawValue)" }
    public static func labelActions(_ id: LabelID) -> String { "filters-label-actions-\(id.rawValue)" }
}
