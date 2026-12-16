import Foundation

// Activity (reporting): attributed changes as the server derives them from its operation
// log, and the few facts the device's own copy can prove. Sources: upstream OpenTodo
// v1.15.0, docs/api.md "Workspace activity" and "Activity feed", internal/activity/
// activity.go (event kinds) and feed.go (filter categories).

/// What happened, as `event.kind` names it. An open set: an unknown kind is kept and
/// belongs to ``ActivityCategory/other``, as upstream's `FeedKindOf` does.
public struct ActivityKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    public static let created = ActivityKind("created")
    public static let completed = ActivityKind("completed")
    public static let reopened = ActivityKind("reopened")
    public static let deleted = ActivityKind("deleted")
    public static let restored = ActivityKind("restored")
    public static let rescheduled = ActivityKind("rescheduled")
    public static let assigned = ActivityKind("assigned")
    public static let unassigned = ActivityKind("unassigned")
    public static let moved = ActivityKind("moved")
    public static let dependencies = ActivityKind("dependencies")
    public static let archived = ActivityKind("archived")
    public static let unarchived = ActivityKind("unarchived")
    public static let edited = ActivityKind("edited")
    public static let commented = ActivityKind("commented")
    public static let commentEdited = ActivityKind("comment_edited")
    public static let commentDeleted = ActivityKind("comment_deleted")
    public static let timeTracked = ActivityKind("time_tracked")
    public static let timeChanged = ActivityKind("time_changed")

    /// The filter category the kind belongs to.
    public var category: ActivityCategory {
        switch self {
        case .completed, .reopened: .completed
        case .created: .created
        case .commented, .commentEdited, .commentDeleted: .commented
        case .assigned, .unassigned: .assigned
        case .rescheduled: .rescheduled
        case .timeTracked, .timeChanged: .time
        default: .other
        }
    }
}

/// The server's filter categories (`kind=`), in its display order.
public enum ActivityCategory: String, CaseIterable, Hashable, Sendable {
    case completed, created, commented, assigned, rescheduled, time, other
}

/// Who made a change. Only what the server or the device's own data says: a change nobody
/// is recorded for is ``unknown``, never the signed-in account.
public enum ActivityActor: Hashable, Sendable {
    case account(UserID)
    /// Someone using a public link. The event's `actor` is the link's creator, who did not
    /// make the change (upstream public-links D6).
    case publicLink
    /// A guest on a published task page, with the name they typed if it is known.
    case guest(String?)
    /// An automation rule.
    case automation
    case unknown

    /// - Parameters:
    ///   - accountID: The account the change is recorded for.
    ///   - device: The operation's device; its prefix marks changes the account did not
    ///     make itself.
    public init(accountID: String?, device: String?) {
        if let special = ActivityActor(device: device) {
            self = special
        } else if let accountID, !accountID.isEmpty {
            self = .account(UserID(accountID))
        } else {
            self = .unknown
        }
    }

    /// The actor a device alone identifies; `nil` for a person's device.
    public init?(device: String?) {
        guard let device else { return nil }
        if device.hasPrefix("public:") {
            self = .publicLink
        } else if device.hasPrefix("page:") {
            self = .guest(nil)
        } else if device.hasPrefix("rule:") {
            self = .automation
        } else {
            return nil
        }
    }

    public var accountID: UserID? {
        if case let .account(id) = self { id } else { nil }
    }
}

/// One attributed change.
public struct ActivityEvent: Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: ActivityKind
    public var actor: ActivityActor
    /// The account's name as the server sent it; `nil` on the device's own facts.
    public var actorName: String?
    /// `task`, `project`, `comment` or `time_entry`.
    public var entity: String
    public var entityID: String
    /// The task the change belongs to; `nil` for a project's.
    public var taskID: TaskID?
    public var taskTitle: String?
    /// `nil` in the Inbox.
    public var projectID: ProjectID?
    public var projectName: String?
    public var date: Date
    /// The length of a time entry.
    public var minutes: Int?
    /// The new assignee of an ``ActivityKind/assigned`` event.
    public var assigneeID: UserID?
    /// The change deleted its entity. Set for a deleted time entry too, whose kind is
    /// ``ActivityKind/timeChanged``.
    public var deletesEntity: Bool

    public init(
        id: String, kind: ActivityKind, actor: ActivityActor, actorName: String? = nil, entity: String,
        entityID: String, taskID: TaskID? = nil, taskTitle: String? = nil, projectID: ProjectID? = nil,
        projectName: String? = nil, date: Date, minutes: Int? = nil, assigneeID: UserID? = nil,
        deletesEntity: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.actor = actor
        self.actorName = actorName
        self.entity = entity
        self.entityID = entityID
        self.taskID = taskID
        self.taskTitle = taskTitle
        self.projectID = projectID
        self.projectName = projectName
        self.date = date
        self.minutes = minutes
        self.assigneeID = assigneeID
        self.deletesEntity = deletesEntity
    }

    /// Newest first, as the server orders pages: by time, then ID, both descending.
    public static func newestFirst(_ a: ActivityEvent, _ b: ActivityEvent) -> Bool {
        a.date != b.date ? a.date > b.date : a.id > b.id
    }
}

/// Which changes to read.
public struct ActivityQuery: Hashable, Sendable {
    public enum ProjectFilter: Hashable, Sendable {
        case all
        case inbox
        case project(ProjectID)
    }

    /// The first instant included; `nil` for no bound.
    public var from: Date?
    /// The first instant no longer included; `nil` for no bound.
    public var until: Date?
    public var project: ProjectFilter
    public var actor: UserID?
    /// Empty means every category.
    public var categories: Set<ActivityCategory>

    public init(
        from: Date? = nil, until: Date? = nil, project: ProjectFilter = .all, actor: UserID? = nil,
        categories: Set<ActivityCategory> = []
    ) {
        self.from = from
        self.until = until
        self.project = project
        self.actor = actor
        self.categories = categories
    }

    public func includes(_ date: Date) -> Bool {
        if let from, date < from { return false }
        if let until, date >= until { return false }
        return true
    }

    public func matches(_ event: ActivityEvent) -> Bool {
        guard includes(event.date) else { return false }
        switch project {
        case .all: break
        case .inbox: guard event.projectID == nil else { return false }
        case let .project(id): guard event.projectID == id else { return false }
        }
        if let actor, event.actor.accountID != actor { return false }
        return categories.isEmpty || categories.contains(event.kind.category)
    }
}

/// Where a workspace's next page starts. It carries its workspace, so a page can never
/// continue in another one.
public struct ActivityCursor: Hashable, Sendable {
    public var workspaceID: WorkspaceID
    public var value: String

    public init(workspaceID: WorkspaceID, value: String) {
        self.workspaceID = workspaceID
        self.value = value
    }
}

public struct ActivityPage: Hashable, Sendable {
    public var events: [ActivityEvent]
    /// `nil` on the last page.
    public var next: ActivityCursor?

    public init(events: [ActivityEvent], next: ActivityCursor? = nil) {
        self.events = events
        self.next = next
    }
}

/// The changes of one of the account's days (``DayStart``), newest first.
public struct ActivityDay: Identifiable, Hashable, Sendable {
    public var day: CalendarDay
    public var events: [ActivityEvent]
    public var id: CalendarDay { day }

    public init(day: CalendarDay, events: [ActivityEvent]) {
        self.day = day
        self.events = events
    }

    public static func grouping(
        _ events: [ActivityEvent], calendar: Calendar, dayStart: DayStart
    ) -> [ActivityDay] {
        Dictionary(grouping: events) { dayStart.day(of: $0.date, in: calendar) }
            .map { ActivityDay(day: $0.key, events: $0.value.sorted(by: ActivityEvent.newestFirst)) }
            .sorted { $0.day > $1.day }
    }
}

/// Counts over a set of events.
public struct ActivityCounts: Hashable, Sendable {
    /// Tasks that were completed and not reopened later in the same events.
    public var completed = 0
    /// Tasks added.
    public var created = 0
    /// Comments written.
    public var comments = 0
    /// Minutes of the time entries logged, with their latest known length.
    public var minutes = 0
    /// Every event.
    public var changes = 0

    public init(completed: Int = 0, created: Int = 0, comments: Int = 0, minutes: Int = 0, changes: Int = 0) {
        self.completed = completed
        self.created = created
        self.comments = comments
        self.minutes = minutes
        self.changes = changes
    }
}

/// The events summed up per actor, without counting a change twice or giving one nobody is
/// recorded for to a person.
public struct ActivitySummary: Hashable, Sendable {
    public private(set) var total = ActivityCounts()
    /// The signed-in account's own changes.
    public private(set) var mine = ActivityCounts()
    /// Every other account's changes.
    public private(set) var others = ActivityCounts()
    /// Public links, guests, automations and changes without a recorded person.
    public private(set) var unattributed = ActivityCounts()

    /// - Parameter me: The signed-in account. While it is unknown, every account's changes
    ///   are ``unattributed``: they cannot be told apart.
    public init(_ events: [ActivityEvent], me: UserID?) {
        var completionSeen: Set<String> = []
        var latestEntry: [String: ActivityEvent] = [:]
        for event in events.sorted(by: ActivityEvent.newestFirst) {
            add(1, to: \.changes, of: event.actor, me: me)
            switch event.kind {
            case .completed, .reopened:
                // Newest first: the first one seen is how the task was left.
                if completionSeen.insert(event.entityID).inserted, event.kind == .completed {
                    add(1, to: \.completed, of: event.actor, me: me)
                }
            case .created where event.entity == "task":
                add(1, to: \.created, of: event.actor, me: me)
            case .commented:
                add(1, to: \.comments, of: event.actor, me: me)
            case .timeTracked, .timeChanged:
                let latest = latestEntry[event.entityID] ?? event
                latestEntry[event.entityID] = latest
                // Counted where the time was logged, not where an older entry was edited.
                if event.kind == .timeTracked, !latest.deletesEntity {
                    add(latest.minutes ?? event.minutes ?? 0, to: \.minutes, of: event.actor, me: me)
                }
            default:
                break
            }
        }
    }

    private mutating func add(
        _ amount: Int, to count: WritableKeyPath<ActivityCounts, Int>, of actor: ActivityActor, me: UserID?
    ) {
        total[keyPath: count] += amount
        if let me, let account = actor.accountID {
            if account == me { mine[keyPath: count] += amount } else { others[keyPath: count] += amount }
        } else {
            unattributed[keyPath: count] += amount
        }
    }
}
