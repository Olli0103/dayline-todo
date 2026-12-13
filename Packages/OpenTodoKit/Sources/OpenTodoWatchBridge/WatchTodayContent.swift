import Foundation
import OpenTodoModel

// What the Watch's Today screen shows, as pure values: built here (not in the Watch app)
// so it is unit-tested on Linux. The Watch views only turn it into text and symbols.

/// What the due line of a Watch row says. Views turn it into localized text, so the
/// overdue state always has words, never only a colour.
public enum WatchDueSummary: Hashable, Sendable {
    /// Overdue by `days` calendar days (at least 1).
    case overdue(days: Int)
    /// Due today, no time.
    case todayAllDay
    /// Due today at `time`, already converted to the viewer's zone. Views format it
    /// for the user's locale.
    case today(at: Date)
    /// No due date (a task dictated into the Inbox).
    case noDueDate

    public init(item: TodaySnapshot.Item, now: Date, calendar: Calendar) {
        guard let due = item.due else {
            self = .noDueDate
            return
        }
        if item.isOverdue {
            self = .overdue(days: max(1, TodayBucketing.daysOverdue(due, now: now, calendar: calendar)))
            return
        }
        let local = due.local(in: calendar)
        guard let time = local.time else {
            self = .todayAllDay
            return
        }
        let components = DateComponents(
            year: local.date.year, month: local.date.month, day: local.date.day,
            hour: time.hour, minute: time.minute
        )
        if let date = calendar.date(from: components) {
            self = .today(at: date)
        } else {
            self = .todayAllDay
        }
    }
}

/// Everything the Watch Today screen shows: the latest snapshot with the Watch's own
/// changes applied on top.
public struct WatchTodayContent: Hashable, Sendable {
    public struct Row: Identifiable, Hashable, Sendable {
        public var item: TodaySnapshot.Item
        public var due: WatchDueSummary
        /// The state of the latest change made on this Watch, or `nil` when the row
        /// shows the snapshot unchanged.
        public var change: SyncState?
        public var id: TaskID { item.id }
        public var isCompleted: Bool { item.isCompleted }
        /// 1 (highest) to 4 (``TaskItem/defaultPriority``, "no priority"), from the
        /// snapshot (``TodaySnapshot/Item/priorityLevel``; 4 from an older iPhone). Tints
        /// the completion circle and is read by VoiceOver, as on iPhone.
        public var priority: Int { item.priorityLevel }
    }

    public var overdue: [Row]
    /// The day's tasks, without This Evening's.
    public var today: [Row]
    /// This Evening: the day's tasks the iPhone lists there (``TodaySnapshot/Item/isEvening``),
    /// after Today. Empty with an older iPhone, whose evening tasks are in ``today``.
    public var evening: [Row]
    /// Tasks dictated on this Watch (they go to the Inbox, not Today).
    public var addedToInbox: [Row]
    /// When the iPhone built the snapshot ("Updated 14:02").
    public var updatedAt: Date
    /// Today tasks that did not fit into the snapshot.
    public var hiddenCount: Int
    /// `true` while no snapshot from the iPhone has arrived yet
    /// (``TodaySnapshot/isPlaceholder``): the Watch shows "Waiting for iPhone", not an
    /// empty Today and no "Updated" time.
    public var isWaitingForPhone: Bool
    /// `true` while the iPhone app is signed out (``TodaySnapshot/isSignedOut``, issue
    /// #149): the Watch shows "Signed out on iPhone" instead of Today and takes no changes.
    public var isPhoneSignedOut: Bool
    /// Changes dropped unsent at a sign-out or account switch ("2 changes not sent"),
    /// until the user dismisses the notice.
    public var discarded: WatchDiscardedChanges?

    /// `true` when Today has nothing to show (the dictated list does not count).
    public var isTodayEmpty: Bool { overdue.isEmpty && today.isEmpty && evening.isEmpty }

    public var allRows: [Row] { overdue + today + evening + addedToInbox }

    public func row(for id: TaskID) -> Row? {
        allRows.first { $0.id == id }
    }

    /// - Parameters:
    ///   - snapshot: The snapshot as shown now (already re-bucketed with the Watch's clock).
    ///   - now: The Watch's time. "Overdue for 2 days" counts the account's days (the
    ///     snapshot's ``TodaySnapshot/dayStartMinutes``).
    public init(snapshot: TodaySnapshot, queue: WatchCommandQueue, now: Date, calendar: Calendar) {
        // Changes the snapshot already reflects are not overlaid again: the snapshot is
        // the truth for them (it also carries rows completed from the Watch today).
        let applied = Set(snapshot.appliedCommandIDs)
        let accountNow = snapshot.accountTime(now, in: calendar)
        func makeRow(_ item: TodaySnapshot.Item) -> Row {
            var item = item
            item.isCompleted = queue.isCompleted(item.id, base: item.isCompleted, applied: applied)
            return Row(
                item: item,
                due: WatchDueSummary(item: item, now: accountNow, calendar: calendar),
                change: queue.latestChange(for: item.id)?.state
            )
        }
        let snapshotIDs = Set(snapshot.items.map(\.id))
        overdue = snapshot.items.filter(\.isOverdue).map(makeRow)
        today = snapshot.items.filter { !$0.isOverdue && !$0.isInEvening }.map(makeRow)
        evening = snapshot.items.filter { !$0.isOverdue && $0.isInEvening }.map(makeRow)
        addedToInbox = queue.dictated
            .filter { !snapshotIDs.contains($0.taskID) }
            .map { makeRow(TodaySnapshot.Item(id: $0.taskID, title: $0.title, due: nil, isOverdue: false)) }
        updatedAt = snapshot.generatedAt
        hiddenCount = snapshot.hiddenCount
        isWaitingForPhone = snapshot.isPlaceholder
        isPhoneSignedOut = snapshot.isSignedOut
        discarded = queue.discarded
    }
}

/// What the Watch asks the user to update when the two apps speak different message
/// schemas (``WatchPeerCompatibility``). Until then, changes stay on the Watch.
public enum WatchUpdateNotice: Hashable, Sendable {
    /// The iPhone app is older: "Update OpenTodo on iPhone".
    case updatePhone
    /// This Watch app is older: "Update OpenTodo on Apple Watch".
    case updateWatch
}

extension WatchPeerCompatibility {
    /// The update the Watch asks for, or `nil` while the iPhone app is compatible (or
    /// has not been heard from).
    public var updateNotice: WatchUpdateNotice? {
        guard case .incompatible = self else { return nil }
        return thisAppNeedsUpdate ? .updateWatch : .updatePhone
    }
}

/// The symbol shown next to a sync state's text. Text comes from the view
/// (Localizable.xcstrings); the symbol never stands alone.
public enum WatchSyncSymbol {
    public static func name(for state: SyncState) -> String {
        switch state {
        case .savedOnWatch: "applewatch"
        case .sentToPhone: "iphone"
        case .synced: "checkmark.icloud"
        case .notSynced: "arrow.triangle.2.circlepath"
        case .failed, .rejected: "exclamationmark.icloud"
        }
    }
}

/// Locale-aware formatting with everything injected, so tests are deterministic.
public enum WatchFormatting {
    /// A short wall-clock time for the user's locale: "14:02" (de), "2:02 PM" (en-US).
    public static func shortTime(
        _ date: Date,
        locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let style = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: timeZone
        )
        return date.formatted(style)
    }

    /// When the snapshot was made, for "Updated …": only the time on the same day
    /// ("14:02"), the short date and time on an earlier day ("10.03.26, 23:10"), so a
    /// snapshot from yesterday never reads as fresh.
    public static func updatedTime(
        _ date: Date,
        now: Date,
        locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        guard CalendarDay(date, in: calendar) != CalendarDay(now, in: calendar) else {
            return shortTime(date, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        }
        let style = Date.FormatStyle(
            date: .numeric,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        )
        return date.formatted(style)
    }
}
