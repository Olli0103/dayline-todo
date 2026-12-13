import Foundation

// Teams (issue #159): shared projects, roles and assignment, as the sync exchange
// describes them. The facts and their sources are in docs/server-contract.md, "Teams". In
// short (upstream OpenTodo v1.15.0): access comes from sharing a project; every member has
// one of four roles; every exchange lists the caller's `memberships` (role, owner, members);
// a task's `assignee_id` names a member of its shared project, or the author in a personal
// scope. Member emails arrive with every exchange and are never decoded or kept here.

/// A role in a shared project: `owner`, `admin`, `editor` or `viewer` (upstream
/// docs/roles-and-assignments.md v1.15.0, "Choose a role"). An open set: a role this client
/// does not know is kept as it came.
public struct ProjectRole: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// "Everything, including deleting the project and handing it over"; exactly one per
    /// project.
    public static let owner = ProjectRole("owner")
    /// "Also rename, recolor and archive the project, and manage members".
    public static let admin = ProjectRole("admin")
    /// "Also add, edit, complete and delete tasks, assign them".
    public static let editor = ProjectRole("editor")
    /// "See the project and its tasks, and comment": "For viewers, the project is
    /// read-only".
    public static let viewer = ProjectRole("viewer")

    public var description: String { rawValue }
}

/// One person on a shared project, as `memberships[].members[]` lists them: the account
/// ID, the display name and the role. Never an email: the exchange sends one, and this
/// client drops it while decoding (docs/server-contract.md, "Teams").
public struct ProjectMember: Identifiable, Hashable, Sendable, Codable {
    public var id: UserID
    /// The display name as the server sends it; may be empty.
    public var name: String
    /// The member's role, `nil` when not sent.
    public var role: ProjectRole?
    /// The version of the member's profile picture (`avatarVersion`, issue #397): part of
    /// the picture's address, so a new picture has a new version. `nil` (the server leaves
    /// the key out) and `0` mean the member has no picture.
    public var avatarVersion: Int?

    public init(id: UserID, name: String, role: ProjectRole? = nil, avatarVersion: Int? = nil) {
        self.id = id
        self.name = name
        self.role = role
        self.avatarVersion = avatarVersion
    }
}

/// The caller's view of one shared project: their own role, the owner and the members
/// (`memberships[]` of the sync exchange: `{projectId, role, ownerId, members}`).
public struct ProjectMembership: Hashable, Sendable, Codable {
    public var projectID: ProjectID
    /// The caller's role in the project, `nil` when not sent.
    public var role: ProjectRole?
    /// The owner's account ID, `nil` when not sent.
    public var ownerID: UserID?
    /// The members, the owner among them, in the server's order.
    public var members: [ProjectMember]

    public init(projectID: ProjectID, role: ProjectRole?, ownerID: UserID? = nil, members: [ProjectMember] = []) {
        self.projectID = projectID
        self.role = role
        self.ownerID = ownerID
        self.members = members
    }

    /// The caller may only view the project: the add box, edit controls and reordering are
    /// off (upstream docs/roles-and-assignments.md v1.15.0). `viewer` reads so, and so does
    /// a membership without a role, as for structure changes (``ProjectRights``, issue
    /// #334); the server decides any other role.
    public var isReadOnly: Bool { role == nil || role == .viewer }
}

/// Who a task is assigned to, as the app names them.
public enum Assignee: Hashable, Sendable {
    /// Nobody: "Unassigned".
    case nobody
    /// The signed-in account: "You".
    case you
    /// Another member of the task's project.
    case member(ProjectMember)
    /// An account that is not among the project's members as last synced (it left, or the
    /// task is in a personal scope of someone else's data): "Someone else".
    case someoneElse(UserID)
}

/// What the task detail's Assignee row offers for one task (issue #159).
public struct TaskAssignment: Hashable, Sendable {
    /// Who the task is assigned to now.
    public var assignee: Assignee
    /// `true` in a shared project with at least one other member: the row names the
    /// assignee and offers ``members``. `false` in the Inbox, an unshared project or a
    /// shared project where the user is the only member: "nobody else can be assigned, so
    /// the Assignee row reads You", and the task is in Assigned to me only when it is
    /// assigned to the user (upstream docs/roles-and-assignments.md v1.15.0, "Assign
    /// tasks").
    public var canAssignOthers: Bool
    /// Who can be chosen: the signed-in account first, then the other members by name.
    /// Empty when the user's own account ID is unknown and nobody else can be assigned.
    public var members: [ProjectMember]
    /// `false` while the user may only view the task's project.
    public var isEditable: Bool

    public init(assignee: Assignee, canAssignOthers: Bool, members: [ProjectMember], isEditable: Bool) {
        self.assignee = assignee
        self.canAssignOthers = canAssignOthers
        self.members = members
        self.isEditable = isEditable
    }
}

/// The account's team data: its own account ID and the shared projects it belongs to, as
/// the last sync exchange listed them. Everything the lists and the task detail need to
/// show roles and assignees (issue #159).
public struct Team: Hashable, Sendable {
    /// The signed-in account (`user.id` of `GET /api/v1/me`), `nil` when unknown. Without
    /// it nothing is hidden, Assigned to me is empty and the user cannot assign themselves.
    public var me: UserID?
    /// The shared projects the account belongs to (`memberships`), in the server's order.
    public var memberships: [ProjectMembership]
    /// The archived projects (``Project/isArchived``, issue #418), which the app shows
    /// read-only: an archived project is "kept as it is" until it is restored (upstream
    /// docs/archived-projects.md v1.15.0). The windows fill this in from their project
    /// list; the repository's own team has none, so it refuses nothing because of it: the
    /// server accepts task writes in an archived project.
    public var archivedProjects: Set<ProjectID>

    public init(me: UserID?, memberships: [ProjectMembership] = [], archivedProjects: Set<ProjectID> = []) {
        self.me = me
        self.memberships = memberships
        self.archivedProjects = archivedProjects
    }

    /// No team data: a repository that knows none.
    public static let none = Team(me: nil)

    /// The membership of `projectID`, `nil` for an unshared project and for no project.
    public func membership(of projectID: ProjectID?) -> ProjectMembership? {
        guard let projectID else { return nil }
        return memberships.first { $0.projectID == projectID }
    }

    /// `true` when `projectID` is shared: the exchange lists it in `memberships`. Upstream
    /// shows a people symbol next to it (docs/sharing.md v1.15.0).
    public func isShared(_ projectID: ProjectID?) -> Bool {
        membership(of: projectID) != nil
    }

    /// The name of the member with `id`: as `projectID`'s membership lists it, else as any
    /// other shared project's does; `nil` when no list gives a name (issue #334).
    public func memberName(of id: UserID, in projectID: ProjectID? = nil) -> String? {
        let named = { (member: ProjectMember) in member.id == id && !member.name.isEmpty }
        if let member = membership(of: projectID)?.members.first(where: named) { return member.name }
        return memberships.lazy.flatMap(\.members).first(where: named)?.name
    }

    /// The member with `id`: as `projectID`'s membership lists them, else as any other
    /// shared project's does; `nil` for an account no membership lists.
    public func member(_ id: UserID, in projectID: ProjectID? = nil) -> ProjectMember? {
        if let member = membership(of: projectID)?.members.first(where: { $0.id == id }) { return member }
        return memberships.lazy.flatMap(\.members).first { $0.id == id }
    }

    /// The role of the member with `id` in `projectID`, `nil` when that project is not
    /// shared, does not list the account or names no role. A role belongs to one project:
    /// it is never taken from another one.
    public func role(of id: UserID, in projectID: ProjectID?) -> ProjectRole? {
        membership(of: projectID)?.members.first { $0.id == id }?.role
    }

    /// The version of the profile picture of the account `id` as the memberships list it
    /// (issue #397): `0` for a listed member without a picture, `nil` for an account no
    /// membership lists (the user's own account while it shares no project, a former
    /// member). The memberships are the account's, so every list names the same version;
    /// the highest one wins should two exchanges ever disagree.
    public func avatarVersion(of id: UserID) -> Int? {
        var version: Int?
        for member in memberships.lazy.flatMap(\.members) where member.id == id {
            version = max(version ?? 0, member.avatarVersion ?? 0)
        }
        return version
    }

    /// `true` when the user may only view `projectID` (``ProjectMembership/isReadOnly``),
    /// or when it is archived (``isArchived(_:)``).
    public func isReadOnly(_ projectID: ProjectID?) -> Bool {
        isArchived(projectID) || (membership(of: projectID)?.isReadOnly ?? false)
    }

    /// `true` when `projectID` is one of ``archivedProjects``.
    public func isArchived(_ projectID: ProjectID?) -> Bool {
        guard let projectID else { return false }
        return archivedProjects.contains(projectID)
    }

    /// `true` when the user may only view the project of `task`. A task without a project is
    /// the user's own.
    public func isReadOnly(_ task: TaskItem) -> Bool {
        isReadOnly(task.projectID)
    }

    /// `true` when the account shares at least one project: the app offers Assigned to me
    /// and the Assignee row ("Assigned to me only where tasks can be assigned: when the
    /// account shares a project", upstream web/src/app/ViewsView.tsx v1.15.0).
    public var sharesProjects: Bool { !memberships.isEmpty }

    /// `true` when a shared project has a member other than the user: Today and Upcoming
    /// offer "Show tasks assigned to others" (upstream web/src/app/task-list/ListMenu.tsx
    /// v1.15.0: shown when a membership lists a member who is not the user). `false` while
    /// the user's own ID is unknown.
    public var hasOtherMembers: Bool {
        guard let me else { return false }
        return memberships.contains { membership in membership.members.contains { $0.id != me } }
    }

    // MARK: Assignment

    /// `true` when `task` is assigned to someone other than the user: Today and Upcoming
    /// leave it out unless "Show tasks assigned to others" is on (upstream
    /// web/src/lib/dayLists.ts v1.15.0, `assignedToSomeoneElse`: `!!me && !!assignee_id &&
    /// assignee_id !== me`). `false` while the user's own ID is unknown.
    public func isAssignedToSomeoneElse(_ task: TaskItem) -> Bool {
        guard let me, let assignee = task.assigneeID else { return false }
        return assignee != me
    }

    /// `true` when `task` is assigned to the user: it is in Assigned to me (upstream
    /// web/src/lib/listGroups.ts v1.15.0: `!!userId && task.assignee_id === userId`).
    public func isAssignedToMe(_ task: TaskItem) -> Bool {
        guard let me else { return false }
        return task.assigneeID == me
    }

    /// Who `task` is assigned to, named from its project's members.
    public func assignee(of task: TaskItem) -> Assignee {
        guard let id = task.assigneeID else { return .nobody }
        if id == me { return .you }
        if let member = membership(of: task.projectID)?.members.first(where: { $0.id == id }) {
            return .member(member)
        }
        return .someoneElse(id)
    }

    /// What the Assignee row of `task` shows and offers. In a shared project: its members,
    /// the user first ("You"), then by name. Elsewhere only the user: "in a personal scope:
    /// only the author" (upstream docs/sync.md v1.15.0, "Sharing scopes").
    public func assignment(of task: TaskItem) -> TaskAssignment {
        let assignee = assignee(of: task)
        let isEditable = !isReadOnly(task)
        guard let membership = membership(of: task.projectID) else {
            let members = me.map { [ProjectMember(id: $0, name: "")] } ?? []
            return TaskAssignment(assignee: assignee, canAssignOthers: false, members: members, isEditable: isEditable)
        }
        let members = Self.ordered(membership.members, me: me)
        let canAssignOthers = members.contains { $0.id != me }
        return TaskAssignment(
            assignee: assignee, canAssignOthers: canAssignOthers, members: members, isEditable: isEditable)
    }

    /// The user first, then by name (empty names last), then by ID; each account once.
    static func ordered(_ members: [ProjectMember], me: UserID?) -> [ProjectMember] {
        var seen: Set<UserID> = []
        let unique = members.filter { seen.insert($0.id).inserted }
        return unique.sorted { a, b in
            if (a.id == me) != (b.id == me) { return a.id == me }
            if a.name.isEmpty != b.name.isEmpty { return !a.name.isEmpty }
            let byName = a.name.localizedStandardCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.id < b.id
        }
    }

    // MARK: Lists

    /// `buckets` without the tasks assigned to someone else.
    public func withoutOthersTasks(_ buckets: TodayBuckets) -> TodayBuckets {
        guard me != nil else { return buckets }
        return TodayBuckets(
            overdue: withoutOthersTasks(buckets.overdue), today: withoutOthersTasks(buckets.today),
            evening: withoutOthersTasks(buckets.evening))
    }

    /// `days` without the tasks assigned to someone else; a day left without tasks is
    /// dropped (a day is never empty).
    public func withoutOthersTasks(_ days: [UpcomingDay]) -> [UpcomingDay] {
        guard me != nil else { return days }
        return days.compactMap { day in
            let kept = withoutOthersTasks(day.tasks)
            return kept.isEmpty ? nil : UpcomingDay(day: day.day, tasks: kept)
        }
    }

    /// `tasks` without the ones assigned to someone else, in the order given.
    public func withoutOthersTasks(_ tasks: [TaskItem]) -> [TaskItem] {
        guard me != nil else { return tasks }
        return tasks.filter { !isAssignedToSomeoneElse($0) }
    }

    // MARK: Writes

    /// The sharing scope of `projectID`: the project itself when it is shared, `nil` for the
    /// user's personal scope (the Inbox and unshared projects). "`user:<userId>` holds a
    /// user's Inbox, unshared projects …; `project:<projectId>` holds a shared project and
    /// its tasks" (upstream docs/sync.md v1.15.0, "Sharing scopes").
    public func scope(of projectID: ProjectID?) -> ProjectID? {
        isShared(projectID) ? projectID : nil
    }

    /// `true` when a task in `origin` would change its sharing scope by moving to
    /// `destination`: the server refuses that `project_id` (`scope_change`), so the move is
    /// a copy plus a tombstone (issue #334).
    public func crossesSharing(from origin: ProjectID?, to destination: ProjectID?) -> Bool {
        scope(of: origin) != scope(of: destination)
    }

    /// `true` when `command` moves a task into another sharing scope (the stored task
    /// `current` decides where it is now), which the repositories perform as
    /// ``StructureIntent/moveTaskAcrossScopes(_:to:)``.
    public func isMoveAcrossSharing(_ command: Command, current: TaskItem?) -> Bool {
        guard case let .move(_, _, from, to) = command else { return false }
        let origin = current?.projectID ?? from.projectID
        return origin != to.projectID && crossesSharing(from: origin, to: to.projectID)
    }

    /// `true` when the user may add, edit, complete and move tasks in `projectID` (the
    /// Inbox and their own projects included): not in a project they may only view. A
    /// project's own add field, Quick Add's targets, Move to Project and drag and drop
    /// offer only such projects (issue #334).
    public func canWriteTasks(in projectID: ProjectID?) -> Bool {
        !isReadOnly(projectID)
    }

    /// Why `command` cannot be made on `current` (the stored task, `nil` for a new one)
    /// because of the user's role, or `nil` when it can: any task write in a project the
    /// user may only view, also a move out of or into one, is
    /// ``UnsupportedWrite/readOnlyProject``. A move into or out of a shared project is
    /// allowed: the repository makes it a copy in the destination plus a tombstone on the
    /// original (``isMoveAcrossSharing(_:current:)``, issue #334).
    ///
    /// Reminder commands are never refused: a reminder is the user's own, also on a task
    /// they may only view. Comment commands are not refused either: "Any member who can
    /// read a task SHALL be able to comment on it, viewers included" (upstream
    /// openspec/specs/comments/spec.md v1.15.0); who may delete a comment is the server's
    /// check.
    public func refusal(for command: Command, current: TaskItem?) -> UnsupportedWrite? {
        switch command {
        case .addReminder, .updateReminder, .deleteReminder, .addComment, .deleteComment:
            return nil
        case let .move(_, _, from, to):
            let origin = current?.projectID ?? from.projectID
            return isReadOnly(origin) || isReadOnly(to.projectID) ? .readOnlyProject : nil
        case let .create(_, task), let .delete(_, task):
            return isReadOnly(current?.projectID ?? task.projectID) ? .readOnlyProject : nil
        default:
            return isReadOnly(current?.projectID) ? .readOnlyProject : nil
        }
    }
}
