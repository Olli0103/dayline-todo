import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The days Reporting covers, in the account's days (``DayStart``).
public enum ReportingPeriod: Hashable, Sendable {
    case today
    /// Today and the six days before it.
    case lastSevenDays
    /// Today and the 29 days before it.
    case lastThirtyDays
    /// Both days included, in either order.
    case custom(CalendarDay, CalendarDay)

    /// The first and the last day, given today's.
    public func days(today: CalendarDay) -> (first: CalendarDay, last: CalendarDay) {
        switch self {
        case .today: (today, today)
        case .lastSevenDays: (today.adding(days: -6), today)
        case .lastThirtyDays: (today.adding(days: -29), today)
        case let .custom(a, b): (min(a, b), max(a, b))
        }
    }
}

/// Whose changes Reporting shows.
public enum ReportingPerson: Hashable, Sendable {
    case everyone
    /// The signed-in account.
    case me
    /// Every other account.
    case team
    case member(UserID)
}

/// How a row names who made a change.
public enum ReportingActor: Hashable, Sendable {
    case you
    case member(String)
    /// An account without a name here.
    case someoneElse
    case publicLink
    case guest(String?)
    case automation
    case notRecorded
}

/// Why Reporting shows less than the server's whole activity.
public enum ReportingLimitation: Hashable, Sendable {
    /// There is no server behind this data (demo, fixtures).
    case noServer
    case offline
    /// The account has to sign in again, or its token may not read activity.
    case signInNeeded
    /// The server does not answer for this workspace.
    case unavailable
    /// The server could not be reached or answered with an error.
    case unreachable
}

/// Reporting: the activity of the current workspace by day, with sums for the user and the
/// team, filtered by period, project, person and kind.
///
/// - **Server first.** Attributed changes come from the server
///   (``ActivityReporting/activity(_:in:after:)``). Without it the screen shows what this
///   device's copy proves (``ActivityReporting/deviceActivity(_:in:)``) and says so
///   (``limitation``); the two are never mixed.
/// - **Sums cover what is loaded.** Up to ``automaticPages`` pages load by themselves; while
///   ``hasMore`` is `true` the view says that the sums are not complete.
/// - **Isolation.** A model belongs to one window's ``TaskLists``, so to one account. Rows
///   are only shown while the window still shows the workspace they were read for.
@Observable
@MainActor
public final class ReportingModel {
    /// Pages of 200 changes read without asking.
    public static let automaticPages = 5

    public var period: ReportingPeriod = .lastSevenDays
    public var project: ActivityQuery.ProjectFilter = .all
    public var person: ReportingPerson = .everyone
    /// Empty means every kind.
    public var categories: Set<ActivityCategory> = []

    /// `true` once the first answer for the current workspace has arrived.
    public private(set) var hasLoaded = false
    public private(set) var isLoading = false
    public private(set) var isLoadingOlder = false
    /// The last attempt to load older changes failed; they can be asked for again.
    public private(set) var olderFailed = false
    /// `nil` while everything shown is the server's current answer.
    public private(set) var limitation: ReportingLimitation?
    /// With a ``limitation``: the rows are an earlier answer of the server, not the
    /// device's own facts.
    public private(set) var showsEarlierAnswer = false

    private var events: [ActivityEvent] = []
    private var next: ActivityCursor?
    private var loaded: Scope?

    @ObservationIgnored private let source: (any ActivityReporting)?
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let workspaces: WorkspaceSwitcherModel
    @ObservationIgnored private let projects: ProjectsModel
    @ObservationIgnored private let team: TeamModel
    @ObservationIgnored private let status: StatusModel
    /// The account's day (``DayContext``) on the model's clock and calendar.
    @ObservationIgnored private let dayContexts: DayContextSource
    @ObservationIgnored private var generation = 0

    /// What a set of rows was read for.
    fileprivate struct Scope: Hashable {
        var workspace: WorkspaceID?
        var query: ActivityQuery
    }

    /// - Parameter source: Where the activity comes from; `repository` itself unless a test
    ///   scripts it.
    public init(
        repository: any Repository, source: (any ActivityReporting)? = nil, workspaces: WorkspaceSwitcherModel,
        projects: ProjectsModel, team: TeamModel, status: StatusModel,
        now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent
    ) {
        self.source = source ?? (repository as? any ActivityReporting)
        self.repository = repository
        self.workspaces = workspaces
        self.projects = projects
        self.team = team
        self.status = status
        dayContexts = repository.dayContexts(calendars: .fixed(calendar), now: now)
    }

    // MARK: - What to load

    /// Everything that needs a new answer: the view runs ``reload()`` whenever it changes.
    /// Going on- or offline counts, and so do the unsent changes: offline each one is a row
    /// of its own, online only whether any is still on its way to the server matters.
    public struct LoadKey: Hashable {
        fileprivate var scope: Scope
        fileprivate var isOffline: Bool
        fileprivate var unsentChanges: Int
    }

    public var loadKey: LoadKey {
        let unsent = status.status?.pendingChangeCount ?? 0
        return LoadKey(
            scope: Scope(workspace: workspaces.current, query: query), isOffline: status.isOffline,
            unsentChanges: status.isOffline ? unsent : min(unsent, 1))
    }

    /// The account's day now.
    public var today: CalendarDay { dayContexts.current.today }

    /// The query the filters ask for: whole account days of one ``DayContext``, so the
    /// period's first and last day and their starts follow the same day start.
    var query: ActivityQuery {
        let context = dayContexts.current
        let days = period.days(today: context.today)
        let actor: UserID? =
            switch person {
            case .everyone, .team: nil
            case .me: team.team.me
            case let .member(id): id
            }
        return ActivityQuery(
            from: context.start(of: days.first),
            until: context.start(of: days.last.adding(days: 1)),
            project: project, actor: actor, categories: categories)
    }

    // MARK: - What to show

    /// The loaded changes the filters keep, newest first. None while the window already
    /// shows another workspace than they were read for.
    public var visibleEvents: [ActivityEvent] {
        guard let loaded, loaded.workspace == workspaces.current else { return [] }
        let query = query
        let me = team.team.me
        return events.filter { event in
            guard query.matches(event) else { return false }
            switch person {
            case .everyone, .member: return true
            case .me: return me != nil && event.actor.accountID == me
            case .team: return me != nil && event.actor.accountID != nil && event.actor.accountID != me
            }
        }
    }

    public var days: [ActivityDay] {
        let context = dayContexts.current
        return ActivityDay.grouping(visibleEvents, calendar: context.calendar, dayStart: context.dayStart)
    }

    public var summary: ActivitySummary { ActivitySummary(visibleEvents, me: team.team.me) }

    /// The server holds more changes of the period than are loaded.
    public var hasMore: Bool { next != nil }

    /// The screen can tell the user's changes from the team's.
    public var knowsPeople: Bool { team.team.me != nil }

    /// The projects of the current workspace, for the filter, archived ones last.
    public var projectChoices: [Project] { (projects.rows + projects.archivedRows).map(\.project) }

    /// The other members of the current workspace's shared projects, by name, and anyone
    /// else the loaded changes name: a person who left still has changes.
    public var memberChoices: [ProjectMember] {
        let shown = Set(projects.projects.map(\.id))
        var byID: [UserID: ProjectMember] = [:]
        for membership in team.team.memberships where shown.contains(membership.projectID) {
            for member in membership.members where byID[member.id]?.name.isEmpty ?? true { byID[member.id] = member }
        }
        if loaded?.workspace == workspaces.current {
            for event in events {
                guard let id = event.actor.accountID, byID[id] == nil, let name = event.actorName else { continue }
                byID[id] = ProjectMember(id: id, name: name)
            }
        }
        if case let .member(id) = person, byID[id] == nil {
            byID[id] = ProjectMember(id: id, name: team.team.memberName(of: id) ?? "")
        }
        if let me = team.team.me { byID[me] = nil }
        return byID.values.sorted { a, b in
            let byName = a.name.localizedStandardCompare(b.name)
            return byName == .orderedSame ? a.id < b.id : byName == .orderedAscending
        }
    }

    /// There is, or was, someone else in the current workspace.
    public var hasTeam: Bool { !memberChoices.isEmpty }

    public func actor(of event: ActivityEvent) -> ReportingActor {
        switch event.actor {
        case let .account(id): name(of: id, sent: event.actorName, in: event.projectID)
        case .publicLink: .publicLink
        case let .guest(name): .guest(name)
        case .automation: .automation
        case .unknown: .notRecorded
        }
    }

    /// Who an ``ActivityKind/assigned`` event assigned the task to.
    public func assignee(of event: ActivityEvent) -> ReportingActor? {
        guard event.kind == .assigned, let id = event.assigneeID else { return nil }
        return name(of: id, sent: nil, in: event.projectID)
    }

    private func name(of id: UserID, sent: String?, in project: ProjectID?) -> ReportingActor {
        if id == team.team.me { return .you }
        return (sent ?? team.team.memberName(of: id, in: project)).map(ReportingActor.member) ?? .someoneElse
    }

    // MARK: - Opening a task

    /// The task to open for a row: the event's own, or the one that replaced it when it
    /// moved between a shared and a personal project. `nil` when this device no longer
    /// holds it (deleted, or a project the account left).
    public func taskToOpen(for event: ActivityEvent) async -> TaskID? {
        guard let id = event.taskID else { return nil }
        if await isOnDevice(id) { return id }
        if let moved = await repository.replacement(of: id), await isOnDevice(moved) { return moved }
        return nil
    }

    private func isOnDevice(_ id: TaskID) async -> Bool {
        (try? await repository.currentTask(id)) != nil
    }

    // MARK: - Loading

    /// Reads the current filters' changes again. A newer call, or cancelling the task,
    /// makes this one's answer count for nothing.
    ///
    /// - Parameter asksServer: Ask the server even while the app is offline (pull to
    ///   refresh, Try Again).
    public func reload(asksServer: Bool = false) async {
        generation += 1
        let run = generation
        if let loaded, loaded.workspace != workspaces.current { leaveWorkspace() }
        let scope = Scope(workspace: workspaces.current, query: query)
        isLoading = true
        isLoadingOlder = false
        olderFailed = false
        defer { if run == generation { isLoading = false } }

        guard let source else {
            show([], next: nil, for: scope, limitation: .noServer)
            return
        }
        guard !status.isOffline || asksServer else {
            await showDeviceActivity(from: source, for: scope, because: .offline, run: run)
            return
        }
        do {
            let page = try await source.activity(scope.query, in: scope.workspace, after: nil)
            guard isCurrent(run) else { return }
            show(page.events, next: page.next, for: scope, limitation: nil)
        } catch let error as ActivityReportError {
            await showDeviceActivity(from: source, for: scope, because: limitation(for: error), run: run)
            return
        } catch is CancellationError {
            return
        } catch {
            await showDeviceActivity(from: source, for: scope, because: .unreachable, run: run)
            return
        }
        await loadPages(Self.automaticPages - 1, run: run)
    }

    /// Loads more of the period after the automatic pages.
    public func loadOlder() async {
        guard hasMore, !isLoading, !isLoadingOlder, loaded?.workspace == workspaces.current else { return }
        await loadPages(Self.automaticPages, run: generation)
    }

    private func loadPages(_ count: Int, run: Int) async {
        guard let source, let scope = loaded, next != nil, count > 0 else { return }
        isLoadingOlder = true
        olderFailed = false
        defer { if run == generation { isLoadingOlder = false } }
        for _ in 0..<count {
            guard let cursor = next else { return }
            do {
                let page = try await source.activity(scope.query, in: scope.workspace, after: cursor)
                guard isCurrent(run) else { return }
                // A change made while paging can move an event to a later page.
                let known = Set(events.map(\.id))
                events += page.events.filter { !known.contains($0.id) }
                // A server that repeats its cursor would never end.
                next = page.next == cursor ? nil : page.next
            } catch {
                if isCurrent(run), !(error is CancellationError) { olderFailed = true }
                return
            }
        }
    }

    private func showDeviceActivity(
        from source: any ActivityReporting, for scope: Scope, because limitation: ReportingLimitation, run: Int
    ) async {
        // An answer the server gave for the same filters says more than the device can.
        if loaded == scope, self.limitation == nil || showsEarlierAnswer {
            guard isCurrent(run) else { return }
            self.limitation = limitation
            showsEarlierAnswer = true
            return
        }
        do {
            let events = try await source.deviceActivity(scope.query, in: scope.workspace)
            guard isCurrent(run) else { return }
            show(events, next: nil, for: scope, limitation: limitation)
        } catch {
            guard isCurrent(run), !(error is CancellationError) else { return }
            show([], next: nil, for: scope, limitation: limitation)
        }
    }

    private func show(
        _ events: [ActivityEvent], next: ActivityCursor?, for scope: Scope, limitation: ReportingLimitation?
    ) {
        self.events = events
        self.next = next
        self.limitation = limitation
        showsEarlierAnswer = false
        loaded = scope
        hasLoaded = true
    }

    /// The window shows another workspace: its projects and people are others.
    private func leaveWorkspace() {
        events = []
        next = nil
        loaded = nil
        hasLoaded = false
        limitation = nil
        showsEarlierAnswer = false
        project = .all
        if case .member = person { person = .everyone }
    }

    private func isCurrent(_ run: Int) -> Bool { run == generation && !Task.isCancelled }

    private func limitation(for error: ActivityReportError) -> ReportingLimitation {
        switch error {
        case .noServer: .noServer
        case .unavailable: .unavailable
        case .connection(.offline): .offline
        case let .connection(error) where error.requiresSignIn: .signInNeeded
        case .connection: .unreachable
        }
    }
}

extension TaskLists {
    /// The model of the Reporting screen for this window.
    public func reportingModel(calendar: Calendar = .autoupdatingCurrent) -> ReportingModel {
        ReportingModel(
            repository: repository, workspaces: workspaces, projects: projects, team: team, status: status, now: now,
            calendar: calendar)
    }
}
