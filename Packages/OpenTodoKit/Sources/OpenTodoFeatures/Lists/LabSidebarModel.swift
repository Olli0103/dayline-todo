import Foundation
import Observation
import OpenTodoModel

// The Labs sidebar across several servers: one list of every account's projects, with
// pins, a custom order, hidden projects and saved views. All of it is kept on this device
// as project references (owner + ID) and the names the user typed for views; no project
// name, colour or server name is ever stored, so nothing of a source that is not passed
// in can be shown.

/// The projects of one account, as passed to the Labs sidebar: one source per server.
public struct LabProjectSource: Hashable, Sendable {
    public var owner: RouteOwner
    /// The label shown with the source's projects (the server's or account's name).
    public var name: String
    public var projects: [Project]
    public var workspaces: [Workspace] = []

    public init(owner: RouteOwner, name: String, projects: [Project], workspaces: [Workspace] = []) {
        self.owner = owner
        self.name = name
        self.projects = projects
        self.workspaces = workspaces
    }
}

/// A named saved view: the projects added to it by hand, and those whose name matches
/// its filter (either is enough). A view with neither shows nothing.
public struct LabSavedView: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Projects added by hand, of any owner.
    public var projects: [ProjectRef]
    /// Text a project's name must contain to be in the view without being added; empty
    /// for none.
    public var filter: String

    public init(id: String = UUID().uuidString, name: String, projects: [ProjectRef] = [], filter: String = "") {
        self.id = id
        self.name = name
        self.projects = projects
        self.filter = filter
    }
}

/// What the user arranged in the Labs sidebar. References only; see ``content(for:filter:)``
/// for what of it is shown.
public struct LabSidebarLayout: Codable, Hashable, Sendable {
    /// Pinned projects, in the order they show.
    public private(set) var pinned: [ProjectRef] = []
    public private(set) var hidden: Set<ProjectRef> = []
    /// The custom order: projects listed here come first within their source, in this
    /// order; the rest follow by `(position, id)`.
    public private(set) var order: [ProjectRef] = []
    public private(set) var views: [LabSavedView] = []
    /// The view the sidebar shows; `nil` for all projects.
    public private(set) var activeViewID: String?

    public init() {}

    // MARK: Pins and hidden projects

    public func isPinned(_ ref: ProjectRef) -> Bool { pinned.contains(ref) }

    public mutating func setPinned(_ ref: ProjectRef, _ isPinned: Bool) {
        if !isPinned {
            pinned.removeAll { $0 == ref }
        } else if !pinned.contains(ref) {
            pinned.append(ref)
        }
    }

    public mutating func setHidden(_ ref: ProjectRef, _ isHidden: Bool) {
        if isHidden { hidden.insert(ref) } else { hidden.remove(ref) }
    }

    // MARK: Order

    /// Moves rows of the Pinned section. `shown` is the section as displayed; pins that
    /// are not shown (filtered, hidden, of a missing source) keep their slots.
    public mutating func movePinned(shown: [ProjectRef], fromOffsets: IndexSet, toOffset: Int) {
        pinned = Self.reslotted(pinned, shown: shown, fromOffsets: fromOffsets, toOffset: toOffset)
    }

    /// Moves rows of one source's section. `shown` is the section as displayed; the
    /// source's other projects (pinned, hidden, filtered) keep their slots.
    public mutating func moveProjects(
        of source: LabProjectSource, shown: [ProjectRef], fromOffsets: IndexSet, toOffset: Int
    ) {
        let full = sorted(source).map { ProjectRef($0.id, owner: source.owner) }
        let moved = Self.reslotted(full, shown: shown, fromOffsets: fromOffsets, toOffset: toOffset)
        guard moved != full else { return }
        order = order.filter { $0.owner != source.owner } + moved
    }

    /// `full` with the rows of `shown` rearranged among the slots they hold.
    private static func reslotted(
        _ full: [ProjectRef], shown: [ProjectRef], fromOffsets: IndexSet, toOffset: Int
    ) -> [ProjectRef] {
        let inFull = Set(full)
        guard shown.allSatisfy(inFull.contains), Set(shown).count == shown.count else { return full }
        let target = min(max(toOffset, 0), shown.count)
        let before = shown.indices.filter { $0 < target && !fromOffsets.contains($0) }.map { shown[$0] }
        let lifted = shown.indices.filter { fromOffsets.contains($0) }.map { shown[$0] }
        let after = shown.indices.filter { $0 >= target && !fromOffsets.contains($0) }.map { shown[$0] }
        var next = (before + lifted + after).makeIterator()
        let slots = Set(shown)
        return full.map { slots.contains($0) ? (next.next() ?? $0) : $0 }
    }

    // MARK: Saved views

    /// Adds a view and shows it. `nil` when the name is blank.
    @discardableResult
    public mutating func addView(
        name: String, filter: String = "", projects: [ProjectRef] = [], id: String = UUID().uuidString
    ) -> LabSavedView? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !views.contains(where: { $0.id == id }) else { return nil }
        let view = LabSavedView(
            id: id, name: name, projects: projects,
            filter: filter.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        views.append(view)
        activeViewID = id
        return view
    }

    /// Renames a view; a blank name changes nothing.
    public mutating func renameView(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = views.firstIndex(where: { $0.id == id }) else { return }
        views[index].name = name
    }

    public mutating func removeView(_ id: String) {
        views.removeAll { $0.id == id }
        if activeViewID == id { activeViewID = nil }
    }

    /// Shows a view, or all projects for `nil` or an unknown ID.
    public mutating func activateView(_ id: String?) {
        activeViewID = views.contains { $0.id == id } ? id : nil
    }

    /// Adds a project to a view by hand, or takes it out again.
    public mutating func setProject(_ ref: ProjectRef, inView id: String, _ isMember: Bool) {
        guard let index = views.firstIndex(where: { $0.id == id }) else { return }
        views[index].projects.removeAll { $0 == ref }
        if isMember { views[index].projects.append(ref) }
    }

    // Optional so layouts saved before the workspace picker still decode.
    private var excludedSpaces: Set<RoutedSpace>?
    private var foldedServers: Set<RouteOwner>?

    private struct RoutedSpace: Codable, Hashable, Sendable {
        let owner: RouteOwner
        let id: WorkspaceID
    }

    public func includes(_ id: WorkspaceID, on owner: RouteOwner) -> Bool {
        excludedSpaces?.contains(RoutedSpace(owner: owner, id: id)) != true
    }

    public mutating func setIncluded(_ id: WorkspaceID, on owner: RouteOwner, _ included: Bool) {
        let key = RoutedSpace(owner: owner, id: id)
        var spaces = excludedSpaces ?? []
        if included { spaces.remove(key) } else { spaces.insert(key) }
        excludedSpaces = spaces.isEmpty ? nil : spaces
    }

    public func isExpanded(_ owner: RouteOwner) -> Bool { foldedServers?.contains(owner) != true }

    public mutating func toggleServer(_ owner: RouteOwner) {
        var folded = foldedServers ?? []
        if !folded.insert(owner).inserted { folded.remove(owner) }
        foldedServers = folded.isEmpty ? nil : folded
    }

    // MARK: Removed accounts

    /// Drops everything stored about `owner`'s projects, for an account that was removed.
    public mutating func forget(_ owner: RouteOwner) {
        excludedSpaces = excludedSpaces?.filter { $0.owner != owner }
        foldedServers?.remove(owner)
        pinned.removeAll { $0.owner == owner }
        hidden = hidden.filter { $0.owner != owner }
        order.removeAll { $0.owner == owner }
        for index in views.indices { views[index].projects.removeAll { $0.owner == owner } }
    }

    // MARK: Content

    /// The view the sidebar shows, if it still exists.
    public var activeView: LabSavedView? {
        guard let activeViewID else { return nil }
        return views.first { $0.id == activeViewID }
    }

    /// What the sidebar shows for `sources`, narrowed to the active view and to names
    /// containing `filter`.
    ///
    /// Only projects of `sources` appear: a pin, a hidden project or a view member whose
    /// source or project is not passed in is left out (and kept, in case it comes back).
    /// When two sources name the same owner, the first counts. Archived projects are left
    /// out, as everywhere in the app.
    public func content(for sources: [LabProjectSource], filter: String = "") -> LabSidebarContent {
        let view = activeView
        let members = Set(view?.projects ?? [])
        let viewFilter = Self.folded(view?.filter ?? "")
        let search = Self.folded(filter)

        var seenOwners: Set<RouteOwner> = []
        var available: [ProjectRef: LabSidebarContent.Row] = [:]
        var sections: [LabSidebarContent.SourceSection] = []
        var hiddenRows: [LabSidebarContent.Row] = []

        for source in sources where seenOwners.insert(source.owner).inserted {
            var rows: [LabSidebarContent.Row] = []
            let partition = WorkspacePartition(workspaces: source.workspaces, projects: source.projects)
            var matching: [Project] = []
            for project in sorted(source) where !project.isArchived {
                let ref = ProjectRef(project.id, owner: source.owner)
                let row = LabSidebarContent.Row(
                    ref: ref, name: project.name, ownerName: source.name, color: project.color,
                    isPinned: pinned.contains(ref), isHidden: hidden.contains(ref)
                )
                available[ref] = row
                let name = Self.folded(project.name)
                guard search.isEmpty || name.contains(search) else { continue }
                if row.isHidden {
                    hiddenRows.append(row)
                    continue
                }
                if view != nil {
                    guard members.contains(ref) || (!viewFilter.isEmpty && name.contains(viewFilter)) else { continue }
                }
                // Favorites are shortcuts and remain accessible when their server is folded
                // or their workspace is filtered out of the tree.
                if let space = partition.workspace(ofProject: project.id), !includes(space, on: source.owner) { continue }
                matching.append(project)
            }
            for entry in ProjectsModel.hierarchy(inOrder: matching) {
                guard var row = available[ProjectRef(entry.id, owner: source.owner)] else { continue }
                row.depth = entry.depth
                rows.append(row)
            }
            if !rows.isEmpty {
                sections.append(.init(owner: source.owner, name: source.name, rows: rows))
            }
        }

        let pinnedRows = pinned.compactMap { ref -> LabSidebarContent.Row? in
            guard let row = available[ref], !row.isHidden else { return nil }
            let name = Self.folded(row.name)
            guard search.isEmpty || name.contains(search) else { return nil }
            if view != nil {
                guard members.contains(ref) || (!viewFilter.isEmpty && name.contains(viewFilter)) else { return nil }
            }
            return row
        }
        return LabSidebarContent(
            pinned: pinnedRows, sources: sections, hidden: hiddenRows, views: views, activeView: view
        )
    }

    /// The source's projects (each ID once, archived ones included) in the custom order,
    /// the rest after them by `(position, id)`.
    private func sorted(_ source: LabProjectSource) -> [Project] {
        var rank: [ProjectID: Int] = [:]
        for ref in order where ref.owner == source.owner && rank[ref.value] == nil {
            rank[ref.value] = rank.count
        }
        var seen: Set<ProjectID> = []
        return source.projects.filter { seen.insert($0.id).inserted }.sorted { lhs, rhs in
            switch (rank[lhs.id], rank[rhs.id]) {
            case let (left?, right?): left < right
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): (lhs.position, lhs.id.rawValue) < (rhs.position, rhs.id.rawValue)
            }
        }
    }

    private static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

/// The Labs sidebar's sections, ready to show.
public struct LabSidebarContent: Hashable, Sendable {
    public struct Row: Hashable, Sendable, Identifiable {
        public var ref: ProjectRef
        public var name: String
        /// The name of the row's source: the owner label.
        public var ownerName: String
        public var color: String?
        public var depth: Int = 0
        public var isPinned: Bool
        public var isHidden: Bool
        public var id: ProjectRef { ref }
    }

    public struct SourceSection: Hashable, Sendable, Identifiable {
        public var owner: RouteOwner
        public var name: String
        public var rows: [Row]
        public var id: RouteOwner { owner }
    }

    /// Pinned projects of every source, in pin order.
    public var pinned: [Row]
    /// One section per source that has rows to show, in the order of the sources, including
    /// favorites and excluding hidden projects.
    public var sources: [SourceSection]
    /// Hidden projects of the sources (matching the filter, whatever the view), to show
    /// them again.
    public var hidden: [Row]
    public var views: [LabSavedView]
    public var activeView: LabSavedView?

    /// Whether no project row shows (hidden ones aside).
    public var isEmpty: Bool { pinned.isEmpty && sources.isEmpty }
}

/// The layout in `UserDefaults` on this device, as versioned JSON. Not synced: nothing
/// here writes to iCloud or to a server.
public struct LabSidebarStore {
    public static let currentVersion = 1

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "OpenTodoLabSidebar") {
        self.defaults = defaults
        self.key = key
    }

    private struct Stored: Codable {
        var version: Int
        var layout: LabSidebarLayout
    }

    private struct Version: Decodable {
        var version: Int
    }

    /// The stored layout; an empty one when nothing is stored, or what is stored is
    /// damaged or of another version.
    public func load() -> LabSidebarLayout {
        guard let data = defaults.data(forKey: key),
            let version = try? JSONDecoder().decode(Version.self, from: data),
            version.version == Self.currentVersion,
            let stored = try? JSONDecoder().decode(Stored.self, from: data)
        else { return LabSidebarLayout() }
        return stored.layout
    }

    public func save(_ layout: LabSidebarLayout) {
        guard let data = try? JSONEncoder().encode(Stored(version: Self.currentVersion, layout: layout)) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The Labs sidebar's layout, loaded once and saved on every change.
@MainActor
@Observable
public final class LabSidebarModel {
    public private(set) var layout: LabSidebarLayout
    @ObservationIgnored private let store: LabSidebarStore

    public init(store: LabSidebarStore = LabSidebarStore()) {
        self.store = store
        layout = store.load()
    }

    /// Applies `change` to the layout and saves it when it changed.
    public func update(_ change: (inout LabSidebarLayout) -> Void) {
        var next = layout
        change(&next)
        guard next != layout else { return }
        layout = next
        store.save(next)
    }
}
