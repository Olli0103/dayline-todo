import Foundation
import OpenTodoModel
import OpenTodoWatchBridge

/// What the Today widget shows at one moment: built from the app's latest
/// ``SharedTodayState`` and the commands still waiting in the queue, on the widget's own
/// clock. The logic lives here so it is tested on Linux; the widget only draws it.
///
/// - **Rows:** the open Overdue, Today and This Evening tasks in the app's order,
///   re-bucketed at the account's day start (``TodaySnapshot/rebucketed(now:calendar:)``),
///   so after the day turned without new data yesterday's tasks show as overdue and the new
///   day's tasks join: the app sends a week at a time (``TodaySnapshot/ahead``).
/// - **Age:** ``freshness`` says when the state is of an earlier day ("As of …") or too old
///   to know today's tasks at all.
/// - **Completed in the widget:** a task with a queued completion stays in its place,
///   checked, until the app took the command in and wrote a new state without it, or the
///   day turned. Until then a tap reopens it
///   (``WidgetCompletion/reopen(taskID:drawnFor:state:queued:at:id:)``). Tasks
///   completed elsewhere are not listed: the widget shows what is left to do.
/// - **States:** ``Status/signedOut`` while the app says no account is signed in;
///   ``Status/notReady`` before the app wrote anything readable (never opened since the
///   widget was installed, or an app of another version).
public struct WidgetTodayContent: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case notReady
        case signedOut
        case ready
    }

    public struct Row: Hashable, Sendable, Identifiable {
        public var id: TaskID
        public var title: String
        public var due: Due?
        public var deadline: CalendarDay?
        public var isOverdue: Bool
        public var isEvening: Bool
        /// 1 (highest) to 4 (no priority).
        public var priority: Int
        /// Completed in the widget; the app has not taken the change in yet.
        public var isCompleted: Bool
        /// `false` for a task the widget cannot complete (a repeating series).
        public var canComplete: Bool

        public init(
            id: TaskID, title: String, due: Due?, deadline: CalendarDay?, isOverdue: Bool, isEvening: Bool,
            priority: Int, isCompleted: Bool, canComplete: Bool
        ) {
            self.id = id
            self.title = title
            self.due = due
            self.deadline = deadline
            self.isOverdue = isOverdue
            self.isEvening = isEvening
            self.priority = priority
            self.isCompleted = isCompleted
            self.canComplete = canComplete
        }
    }

    public var status: Status
    /// The account whose tasks ``rows`` are; `nil` unless ``status`` is ready. Every row's
    /// link and completion button carries it (issue #60), so a row drawn for one account is
    /// never opened or completed in another that is signed in when it is tapped.
    public var account: SharedAccount?
    /// Overdue first, then Today, then This Evening (the app's order within each group).
    public var rows: [Row]
    /// Open Today tasks, the ones that did not fit into the app's snapshot included, minus
    /// those completed in the widget.
    public var openCount: Int
    /// When the app built the state ("Updated 14:02"); `nil` unless ``status`` is ready.
    public var updatedAt: Date?
    /// Whether the state is of today, of an earlier day but covers today, or too old for it.
    public var freshness: TodaySnapshot.Freshness
    /// The account's day start from the app's state (``TodaySnapshot/dayStart``): which day
    /// a due line calls today. Before it, the previous day is still today, as in the app's
    /// Today list. Midnight unless ``status`` is ready.
    public var dayStart: DayStart

    public init(
        status: Status, account: SharedAccount? = nil, rows: [Row] = [], openCount: Int = 0, updatedAt: Date? = nil,
        freshness: TodaySnapshot.Freshness = .current, dayStart: DayStart = .midnight
    ) {
        self.status = status
        self.account = status == .ready ? account : nil
        self.rows = rows
        self.openCount = openCount
        self.updatedAt = updatedAt
        self.freshness = freshness
        self.dayStart = status == .ready ? dayStart : .midnight
    }

    /// The content at `now`.
    /// - Parameters:
    ///   - state: the app's latest state (``SharedContainer/readState()``).
    ///   - queued: the commands waiting in the queue (``SharedContainer/queuedCommands()``).
    public static func make(
        state: SharedTodayState?, queued: [ExtensionCommand], now: Date, calendar: Calendar
    ) -> WidgetTodayContent {
        guard let state, state.version == ExtensionSchema.version else { return WidgetTodayContent(status: .notReady) }
        guard let account = state.account else { return WidgetTodayContent(status: .signedOut) }
        let completions = queued.compactMap { command -> (id: TaskID, isToday: Bool)? in
            guard command.accountID == account.id, case let .complete(id) = command.action else { return nil }
            let day = state.today.accountDay(command.issuedAt, in: calendar)
            return (id, day >= state.today.accountDay(now, in: calendar))
        }
        let completed = Set(completions.map(\.id))
        // Like a task completed in the app: gone once the day turned.
        let completedEarlier = completed.subtracting(completions.filter(\.isToday).map(\.id))
        let blocked = Set(state.notCompletableTaskIDs)
        let snapshot = state.today.rebucketed(now: now, calendar: calendar)
        let open = snapshot.items.filter { !$0.isCompleted && !completedEarlier.contains($0.id) }
        // The app's order is Overdue, Today, This Evening; after the day turned, rows that
        // became overdue move up (stable within each group).
        let ordered = open.filter(\.isOverdue) + open.filter { !$0.isOverdue && !$0.isInEvening }
            + open.filter { !$0.isOverdue && $0.isInEvening }
        let rows = ordered.map { item in
            Row(
                id: item.id, title: item.title, due: item.due, deadline: item.deadline, isOverdue: item.isOverdue,
                isEvening: item.isInEvening && !item.isOverdue, priority: item.priorityLevel,
                isCompleted: completed.contains(item.id), canComplete: !blocked.contains(item.id))
        }
        let openCount = rows.count { !$0.isCompleted } + snapshot.hiddenCount
        return WidgetTodayContent(
            status: .ready, account: account, rows: rows, openCount: openCount, updatedAt: state.today.generatedAt,
            freshness: state.today.freshness(now: now, calendar: calendar), dayStart: state.today.dayStart)
    }

    /// The account's day at `now` (``dayStart``): the day the list is of, which a due line
    /// on it leaves unsaid.
    public func today(at now: Date, calendar: Calendar) -> CalendarDay {
        dayStart.day(of: now, in: calendar)
    }

    /// When the app built the state, as shown at `now`: the time, with the date on another day
    /// (``WatchFormatting/updatedTime(_:now:locale:calendar:)``).
    public func updatedText(at now: Date, locale: Locale, calendar: Calendar) -> String? {
        updatedAt.map { WatchFormatting.updatedTime($0, now: now, locale: locale, calendar: calendar) }
    }

    /// Where tapping `row` takes the user: its task in this content's account.
    public func link(to row: Row) -> ExtensionLink {
        guard let account, SharedAccount.isUsableID(account.id) else { return .today }
        return .task(row.id, account: account.id)
    }

    /// When the widget should look again without new data: the next start of the
    /// account's day after `now` (rows turn overdue, completed ones disappear). `nil`
    /// unless the content is ready.
    public static func nextDayStart(state: SharedTodayState?, now: Date, calendar: Calendar) -> Date? {
        guard let state, state.account != nil else { return nil }
        let today = state.today.accountDay(now, in: calendar)
        return state.today.start(of: today.adding(days: 1), in: calendar)
    }

    /// The times a timeline made at `now` needs an entry for: now, and each start of the
    /// account's day up to the first one the state does not cover, where the widget begins to
    /// say so. At least the next day's, so a state that is too old already is looked at again.
    /// Empty unless the content is ready.
    public static func timelineDates(state: SharedTodayState?, now: Date, calendar: Calendar) -> [Date] {
        guard let state, state.version == ExtensionSchema.version, state.account != nil else { return [] }
        let today = state.today.accountDay(now, in: calendar)
        let covered = state.today.coveredThrough.map { today.days(until: $0) } ?? 0
        let last = min(max(covered, 0) + 1, maximumTimelineDays)
        return [now] + (1...last).compactMap { state.today.start(of: today.adding(days: $0), in: calendar) }
    }

    /// Enough for the days the app sends; a wrong clock must not make a timeline of years.
    static let maximumTimelineDays = TodayAhead.sharedDays + 2
}

/// A completion made in the Today widget (issue #60).
///
/// The widget's button carries the account whose row it was drawn for. The system runs the
/// button's intent later, when the app may have another account open: the timeline entry on
/// screen is then stale, and the task ID it names can be another task there. So the
/// completion is only queued while the app's state still names that very account; anything
/// else queues nothing, and the widget reloads with the state as it is now.
public enum WidgetCompletion {
    public enum Refusal: Error, Hashable, Sendable {
        /// No readable state, or nobody is signed in.
        case notReady
        /// The button names no account (a timeline entry of a build before issue #60).
        case unowned
        /// Another account is signed in now than the one the row was drawn for.
        case otherAccount
        /// Not a task ID.
        case malformedTask
        /// A task the widget may not complete (a repeating series).
        case notCompletable
    }

    /// The command to queue for a tap on the completion button of `taskID`, drawn for
    /// `account`, with the app's state as it is now.
    public static func command(
        taskID: String, drawnFor account: String?, state: SharedTodayState?, at date: Date,
        id: CommandID = .generate()
    ) -> Result<ExtensionCommand, Refusal> {
        guard let state, state.version == ExtensionSchema.version, let current = state.account else {
            return .failure(.notReady)
        }
        guard let account, SharedAccount.isUsableID(account) else { return .failure(.unowned) }
        guard current.id == account else { return .failure(.otherAccount) }
        let task = TaskID(taskID)
        guard task.isWellFormed else { return .failure(.malformedTask) }
        guard !state.notCompletableTaskIDs.contains(task) else { return .failure(.notCompletable) }
        return .success(
            ExtensionCommand(id: id, accountID: current.id, action: .complete(task), issuedAt: date, source: .widget))
    }

    /// What a tap on the checked circle of a row does (audit G-3).
    public struct Reopening: Hashable, Sendable {
        /// Queue it: the app reopens the task if it took a completion of it in meanwhile,
        /// which the widget cannot know (the row on screen may be of an older timeline
        /// entry, and the app may be taking the completion in at this very moment).
        public var command: ExtensionCommand
        /// The task's completions still queued: remove them, so the app never performs them.
        public var withdrawn: [CommandID]

        public init(command: ExtensionCommand, withdrawn: [CommandID]) {
            self.command = command
            self.withdrawn = withdrawn
        }
    }

    /// What to do for a tap on the checked circle of `taskID`, drawn for `account`, with the
    /// app's state and queue as they are now: take back the completions the app has not
    /// taken in yet and queue a reopen for the one it may have. Refused like a completion
    /// when another account is signed in now.
    public static func reopen(
        taskID: String, drawnFor account: String?, state: SharedTodayState?, queued: [ExtensionCommand],
        at date: Date, id: CommandID = .generate()
    ) -> Result<Reopening, Refusal> {
        guard let state, state.version == ExtensionSchema.version, let current = state.account else {
            return .failure(.notReady)
        }
        guard let account, SharedAccount.isUsableID(account) else { return .failure(.unowned) }
        guard current.id == account else { return .failure(.otherAccount) }
        let task = TaskID(taskID)
        guard task.isWellFormed else { return .failure(.malformedTask) }
        let withdrawn = queued.filter {
            $0.accountID == account && $0.source == .widget && $0.action == .complete(task)
        }.map(\.id)
        let command = ExtensionCommand(id: id, accountID: account, action: .reopen(task), issuedAt: date, source: .widget)
        return .success(Reopening(command: command, withdrawn: withdrawn))
    }
}
