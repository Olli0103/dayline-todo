import Foundation
import OpenTodoModel
import OpenTodoWatchBridge

/// What the Today widget shows at one moment: built from the app's latest
/// ``SharedTodayState`` and the commands still waiting in the queue, on the widget's own
/// clock. The logic lives here so it is tested on Linux; the widget only draws it.
///
/// - **Rows:** the open Overdue, Today and This Evening tasks in the app's order,
///   re-bucketed at the account's day start (``TodaySnapshot/rebucketed(now:calendar:)``),
///   so yesterday's tasks show as overdue after the day turned without new data.
/// - **Completed in the widget:** a task with a queued completion stays in its place,
///   checked, until the app took the command in and wrote a new state without it. Tasks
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

    public init(
        status: Status, account: SharedAccount? = nil, rows: [Row] = [], openCount: Int = 0, updatedAt: Date? = nil
    ) {
        self.status = status
        self.account = status == .ready ? account : nil
        self.rows = rows
        self.openCount = openCount
        self.updatedAt = updatedAt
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
        let completed = Set(
            queued.compactMap { command -> TaskID? in
                guard command.accountID == account.id, case let .complete(id) = command.action else { return nil }
                return id
            })
        let blocked = Set(state.notCompletableTaskIDs)
        let snapshot = state.today.rebucketed(now: now, calendar: calendar)
        let open = snapshot.items.filter { !$0.isCompleted }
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
        let hidden = max(0, state.today.totalCount - state.today.openItemCount)
        let openCount = rows.count { !$0.isCompleted } + hidden
        return WidgetTodayContent(
            status: .ready, account: account, rows: rows, openCount: openCount, updatedAt: state.today.generatedAt)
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
}
