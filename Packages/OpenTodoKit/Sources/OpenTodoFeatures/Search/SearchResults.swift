import Foundation
import OpenTodoModel

/// A project that matches the search, with its parent's name for a sub-project (the
/// name alone may be ambiguous outside the project tree).
public struct SearchProjectResult: Identifiable, Hashable, Sendable {
    public var project: Project
    /// The parent project's name; `nil` for a top-level project.
    public var parentName: String?

    public init(project: Project, parentName: String? = nil) {
        self.project = project
        self.parentName = parentName
    }

    public var id: ProjectID { project.id }

    /// The project is archived: its row says "Archived" (issue #418; upstream docs/search.md
    /// v1.15.0 lists projects, "archived ones are marked").
    public var isArchived: Bool { project.isArchived }
}

/// One group of the search results, in display order: tasks, then projects, then the
/// row that adds the query as a task (docs/design.md, "Search").
public enum SearchGroup: String, Hashable, Sendable, CaseIterable, Identifiable {
    case tasks
    case projects
    /// "Add '…' as task": always the last row, so a failed search becomes a capture.
    case addTask

    public var id: String { rawValue }
}

/// What the iPhone Search screen shows for a query (docs/design.md, "Search";
/// docs/ux-concept.md §3.2).
public struct SearchResults: Hashable, Sendable {
    /// The trimmed query.
    public var query: String
    /// Matching tasks, open ones first (the repository's order).
    public var tasks: [TaskItem]
    /// Projects whose name matches, in the Projects list's order.
    public var projects: [SearchProjectResult]
    /// `true` while the first tasks for ``query`` haven't arrived yet; ``tasks`` then
    /// holds the previous query's, so the list doesn't blank while typing.
    public var isSearching: Bool

    public init(query: String, tasks: [TaskItem], projects: [SearchProjectResult], isSearching: Bool = false) {
        self.query = query
        self.tasks = tasks
        self.projects = projects
        self.isSearching = isSearching
    }

    /// The groups to show, in order. Empty groups are left out; the add row is always
    /// there.
    public var groups: [SearchGroup] {
        var groups: [SearchGroup] = []
        if !tasks.isEmpty { groups.append(.tasks) }
        if !projects.isEmpty { groups.append(.projects) }
        groups.append(.addTask)
        return groups
    }

    /// `true` when the search is done and neither a task nor a project matches.
    public var isNothingFound: Bool {
        !isSearching && tasks.isEmpty && projects.isEmpty
    }

    /// The title the add row offers, and Quick Add starts with: the query as typed,
    /// without surrounding whitespace.
    public var addTaskTitle: String { query }
}

/// Matching project names against the search query, the way the local store matches
/// task titles: case- and diacritic-insensitive, every query word the start of a word
/// in the name ("gar" finds "Garden", "Bauernhaus" finds "Bauernhausküche").
public enum SearchMatching {
    /// The query's words, folded; empty for a blank query.
    public static func terms(_ query: String) -> [String] {
        words(fold(query))
    }

    /// `true` when every term starts a word of `text`. No terms match nothing.
    public static func matches(_ text: String, terms: [String]) -> Bool {
        guard !terms.isEmpty else { return false }
        let haystack = words(fold(text))
        return terms.allSatisfy { term in haystack.contains { $0.hasPrefix(term) } }
    }

    /// The projects whose name matches `query`, in the order of `rows` (the Projects
    /// list: each sub-project below its parent), with their parent's name; then the
    /// matching ones of `archived` (``ProjectsModel/archivedRows``), which a result marks
    /// (``SearchProjectResult/isArchived``, issue #418). An encrypted name never matches: its
    /// stored value is not what the result shows (issue #32).
    public static func projects(
        matching query: String, in rows: [ProjectRow], archived: [ProjectRow] = []
    ) -> [SearchProjectResult] {
        let terms = terms(query)
        guard !terms.isEmpty else { return [] }
        let all = rows + archived
        let names = Dictionary(all.map { ($0.id, $0.project.name) }, uniquingKeysWith: { first, _ in first })
        let found = all.filter { !EncryptedValue.isEncrypted($0.project.name) && matches($0.project.name, terms: terms) }
        return found.map { row in
            SearchProjectResult(project: row.project, parentName: row.project.parentID.flatMap { names[$0] })
        }
    }

    /// The projects "Go to" offers while the query is blank: the first `limit`
    /// top-level projects in list order.
    public static func goToProjects(in rows: [ProjectRow], limit: Int) -> [Project] {
        Array(rows.lazy.filter { $0.depth == 0 }.map(\.project).prefix(max(limit, 0)))
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension SearchModel {
    /// How many projects "Go to" offers.
    public static let goToLimit = 5

    /// The projects "Go to" offers while the query is blank (``SearchMatching/goToProjects(in:limit:)``).
    public var goToProjects: [Project] {
        SearchMatching.goToProjects(in: projects.rows, limit: Self.goToLimit)
    }

    /// The results for the current query, grouped; `nil` while the query is blank.
    /// Projects follow the query at once; tasks arrive from the repository.
    public var groupedResults: SearchResults? {
        let query = trimmedQuery
        guard !query.isEmpty else { return nil }
        return SearchResults(
            query: query,
            tasks: results,
            projects: SearchMatching.projects(matching: query, in: projects.rows, archived: projects.archivedRows),
            isSearching: phase == .searching
        )
    }
}
