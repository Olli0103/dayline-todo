import Foundation
import OpenTodoModel

/// A project as the Projects list shows it: with its own open-task count and, on the
/// top level, its sub-projects for a disclosure group.
public struct ProjectListItem: Identifiable, Hashable, Sendable {
    public var project: Project
    /// 0 for a top-level project, 1 for a sub-project shown inside its parent's
    /// disclosure group. On a project's screen: the depth below that project, from 0.
    public var depth: Int
    /// The project's own open tasks (``OpenTaskCounts/count(for:)``): every task its
    /// screen lists, deferred and Someday ones included, but not those of its
    /// sub-projects.
    public var openCount: Int
    public var progress: Double?
    /// The sub-projects shown under this one. Only top-level items of the Projects list
    /// have any; deeper levels are on the project's own screen.
    public var children: [ProjectListItem]
    /// How many sub-projects (at any depth) this project has that the list doesn't show,
    /// because they are deeper than ``ProjectOutline/visibleLevels``. They are listed on
    /// the project's screen.
    public var hiddenSubprojectCount: Int

    public init(
        project: Project,
        depth: Int,
        openCount: Int,
        progress: Double? = nil,
        children: [ProjectListItem] = [],
        hiddenSubprojectCount: Int = 0
    ) {
        self.project = project
        self.depth = depth
        self.openCount = openCount
        self.progress = progress
        self.children = children
        self.hiddenSubprojectCount = hiddenSubprojectCount
    }

    public var id: ProjectID { project.id }

    /// ``progress`` as the project overview shows it: `nil` (a dash) also for a project
    /// without any task, whose progress is a known 0 that says nothing.
    public var shownProgress: Double? {
        // No open tasks and nothing completed: an empty project.
        openCount == 0 && progress == 0 ? nil : progress
    }
}

/// The project tree, cut to what the iPhone's Projects list shows (docs/design.md,
/// "Information architecture": "sub-projects nested, disclosure, at most two visible
/// levels on iPhone, deeper levels indented on the project's own screen").
///
/// Order and nesting come from ``ProjectsModel/hierarchy(of:)``: server order, each
/// sub-project below its parent; a project whose parent is unknown, or that is caught in
/// a parent cycle, is a top-level project, so nothing is ever hidden for good.
/// Main actor: it builds on ``ProjectsModel/hierarchy(of:)``.
@MainActor
public enum ProjectOutline {
    /// Levels the Projects list shows: top-level projects and their direct sub-projects.
    public static let visibleLevels = 2

    /// The Projects list: top-level projects, each with its direct sub-projects as
    /// ``ProjectListItem/children``. Deeper sub-projects are counted in
    /// ``ProjectListItem/hiddenSubprojectCount`` of the visible sub-project above them.
    /// Archived projects are not among them (``archived(projects:counts:)``, issue #418).
    public static func items(projects: [Project], counts: OpenTaskCounts) -> [ProjectListItem] {
        let rows = ProjectsModel.hierarchy(of: projects.active)
        var items: [ProjectListItem] = []
        for row in rows {
            switch row.depth {
            case 0:
                items.append(item(row.project, depth: 0, counts: counts))
            case 1:
                guard !items.isEmpty else { continue }
                items[items.count - 1].children.append(item(row.project, depth: 1, counts: counts))
            default:
                guard !items.isEmpty, !items[items.count - 1].children.isEmpty else { continue }
                let last = items[items.count - 1].children.count - 1
                items[items.count - 1].children[last].hiddenSubprojectCount += 1
            }
        }
        return items
    }

    /// The sub-projects of `id` at every depth, depth-first in list order, with their
    /// depth below `id` (0 for direct sub-projects): the list on a project's own screen.
    /// Empty for a project without sub-projects or an unknown one, and for an archived
    /// one: archived projects are listed one by one in the Archived section (issue #418).
    public static func subprojects(of id: ProjectID, projects: [Project], counts: OpenTaskCounts) -> [ProjectListItem] {
        let rows = ProjectsModel.hierarchy(of: projects.active)
        guard let start = rows.firstIndex(where: { $0.id == id }) else { return [] }
        let depth = rows[start].depth
        var result: [ProjectListItem] = []
        for row in rows[(start + 1)...] {
            guard row.depth > depth else { break }
            result.append(item(row.project, depth: row.depth - depth - 1, counts: counts))
        }
        return result
    }

    /// The Archived section of the Projects list (issue #418): every archived project by
    /// name, flat, with its open-task count, as upstream's Archived tab lists them
    /// (docs/archived-projects.md v1.15.0).
    public static func archived(projects: [Project], counts: OpenTaskCounts) -> [ProjectListItem] {
        ProjectsModel.archived(of: projects).map { item($0.project, depth: 0, counts: counts) }
    }

    /// The project overview: every active project at every depth, each sub-project after its
    /// parent, or with `archivedOnly` the archived ones (``archived(projects:counts:)``). A
    /// `query` keeps the projects whose name contains it, flat (depth 0), as their parents
    /// may not match. An encrypted name never matches: its stored value is not what the list
    /// shows (issue #32).
    public static func overview(
        projects: [Project], counts: OpenTaskCounts, query: String = "", archivedOnly: Bool = false
    ) -> [ProjectListItem] {
        let items =
            archivedOnly
            ? archived(projects: projects, counts: counts)
            : ProjectsModel.hierarchy(of: projects.active).map { item($0.project, depth: $0.depth, counts: counts) }
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty else { return items }
        return items.filter {
            !EncryptedValue.isEncrypted($0.project.name) && $0.project.name.localizedStandardContains(filter)
        }.map { match in
            var match = match
            match.depth = 0
            return match
        }
    }

    private static func item(_ project: Project, depth: Int, counts: OpenTaskCounts) -> ProjectListItem {
        ProjectListItem(
            project: project, depth: depth, openCount: counts.count(for: project.id),
            progress: counts.progress(for: project.id))
    }
}

/// One row of the iPhone's Projects list (design review P-2): a top-level project, or a
/// sub-project shown under its expanded parent. The parent's row opens its own list, and a
/// disclosure triangle before it shows or hides its sub-projects, so every row of the
/// list is one row of a flat `List` and can be dragged in Edit mode.
public struct ProjectOutlineRow: Identifiable, Hashable, Sendable {
    public var item: ProjectListItem
    /// The top-level project a sub-project is shown under; `nil` for a top-level project.
    public var parentID: ProjectID?

    public init(item: ProjectListItem, parentID: ProjectID? = nil) {
        self.item = item
        self.parentID = parentID
    }

    public var id: ProjectID { item.id }
}

extension ProjectOutline {
    /// The rows of the Projects list: each top-level project, followed by its
    /// sub-projects unless it is in `collapsed`.
    public static func rows(_ items: [ProjectListItem], collapsed: Set<ProjectID>) -> [ProjectOutlineRow] {
        items.flatMap { item in
            [ProjectOutlineRow(item: item)]
                + (collapsed.contains(item.id)
                    ? [] : item.children.map { ProjectOutlineRow(item: $0, parentID: item.id) })
        }
    }

    /// A drag in Edit mode over ``rows(_:collapsed:)`` (`List`'s `onMove`: the moved row's
    /// index and the index it is dropped before) as a move among the dragged project's
    /// siblings: a top-level project among the top-level projects, a sub-project among its
    /// parent's sub-projects. It goes after the siblings that are above the drop point, so a
    /// sub-project dropped outside its parent's rows goes to the first or last place there.
    /// `nil` when the drag moves nothing.
    public static func siblingMove(
        in rows: [ProjectOutlineRow], from source: Int, to destination: Int
    ) -> (siblings: [ProjectListItem], from: Int, to: Int)? {
        guard rows.indices.contains(source) else { return nil }
        let moved = rows[source]
        let siblings = rows.filter { $0.parentID == moved.parentID }
        guard let from = siblings.firstIndex(where: { $0.id == moved.id }) else { return nil }
        let above = rows.prefix(max(0, min(destination, rows.count)))
            .filter { $0.parentID == moved.parentID && $0.id != moved.id }.count
        // `onMove` counts the destination in the list before the move.
        let to = above > from ? above + 1 : above
        guard to != from, to != from + 1 else { return nil }
        return (siblings.map(\.item), from, to)
    }
}
