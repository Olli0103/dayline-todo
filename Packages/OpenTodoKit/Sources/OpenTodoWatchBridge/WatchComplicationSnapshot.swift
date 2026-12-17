import Foundation
import OpenTodoModel

/// What the Watch app leaves in its App Group for its complications and its Smart Stack card
/// (audit G-20; docs/architecture.md, "Watch"): the open count and the next tasks of each of
/// the account's days, made from the latest ``TodaySnapshot`` with the Watch's own changes on
/// top, as the Today list shows them. The complication extension reads nothing else: no
/// account, no server, no change queue.
///
/// - **Days.** One ``Day`` for the account's day the Watch app wrote it on and for each day
///   after it that the iPhone's snapshot covers (``TodaySnapshot/coveredThrough``), each made
///   as the Today list will look at that day's start. The complication's timeline has an entry
///   at every one of those day starts (``entries(now:calendar:)``), at the account's day start
///   (``TodaySnapshot/dayStartMinutes``), so it never shows yesterday's Today after the day
///   turned (the complication's side of audit C-1).
/// - **Only the user's tasks.** The iPhone leaves the tasks assigned to others out of the
///   Watch's snapshot while its lists do (`OthersTasksFilter`), so they are not here either.
/// - **Empty states.** Signed out on the iPhone, or the iPhone shows sample data (the demo,
///   the fixtures): ``Status/signedOut`` or ``Status/demo``, with no days, so no title is kept.
///   Before the first snapshot: ``Status/waitingForPhone``.
/// - **Only newer.** The file follows the Watch's rule for snapshots
///   (``TodaySnapshot/supersedes(_:now:)``, audit G-6): one made from an older snapshot never
///   replaces it (``WatchComplicationFile/update(to:now:)``).
public struct WatchComplicationSnapshot: Hashable, Sendable, Codable {
    /// The version of this file's layout. A file of another version reads as none.
    public static let schemaVersion = 1
    /// The most next tasks a day keeps (the rectangular complication shows two or three).
    public static let maximumNextCount = 3
    /// The most tasks due at a time a day keeps for the Smart Stack.
    public static let maximumScheduledCount = 10
    /// The most days a snapshot keeps: today and the days the iPhone sends ahead.
    public static let maximumDayCount = TodayAhead.sharedDays + 1
    /// How long before and after its time a task due at a time is relevant in the Smart Stack.
    public static let relevanceMargin: TimeInterval = 30 * 60

    public enum Status: String, Hashable, Sendable, Codable {
        /// No snapshot from the iPhone yet.
        case waitingForPhone
        /// The iPhone app is signed out.
        case signedOut
        /// The iPhone app shows sample data (``TodaySnapshot/fixturesAccountKey``).
        case demo
        /// The account's tasks.
        case ready
    }

    /// The iPhone snapshot a complication snapshot was made from: what the rule "only newer"
    /// compares.
    public struct Source: Hashable, Sendable, Codable {
        public var generatedAt: Date
        public var order: TodaySnapshot.Order?

        public init(generatedAt: Date, order: TodaySnapshot.Order?) {
            self.generatedAt = generatedAt
            self.order = order
        }

        /// ``TodaySnapshot/supersedes(_:now:)`` for the snapshots these come from.
        func supersedes(_ other: Source, now: Date) -> Bool {
            TodaySnapshot(generatedAt: generatedAt, items: [], order: order)
                .supersedes(TodaySnapshot(generatedAt: other.generatedAt, items: [], order: other.order), now: now)
        }
    }

    /// One open task.
    public struct Item: Hashable, Sendable, Codable, Identifiable {
        public var id: TaskID
        public var title: String
        /// Overdue on the day it is listed for. The complication says so with a symbol and
        /// words, never by colour alone.
        public var isOverdue: Bool
        /// When it is due, for a task due at a time on the day it is listed for; `nil`
        /// otherwise.
        public var dueAt: Date?

        public init(id: TaskID, title: String, isOverdue: Bool, dueAt: Date? = nil) {
            self.id = id
            self.title = title
            self.isOverdue = isOverdue
            self.dueAt = dueAt
        }
    }

    /// What the complications show on one of the account's days.
    public struct Day: Hashable, Sendable, Codable {
        public var day: CalendarDay
        /// The open Overdue, Today and This Evening tasks, those the iPhone left out of its
        /// snapshot for size included, without those completed on the Watch.
        public var openCount: Int
        /// The first open tasks in the order of the Watch's Today list (Overdue, Today, This
        /// Evening), at most ``maximumNextCount``.
        public var next: [Item]
        /// The open tasks due at a time on this day, earliest first, at most
        /// ``maximumScheduledCount``: the Smart Stack's cards (``relevantTasks(now:calendar:)``).
        public var scheduled: [Item]

        public init(day: CalendarDay, openCount: Int, next: [Item], scheduled: [Item]) {
            self.day = day
            self.openCount = openCount
            self.next = next
            self.scheduled = scheduled
        }
    }

    /// What a complication shows at one moment.
    public enum Display: Hashable, Sendable {
        /// Nothing to show: no Today from the iPhone yet, or the one there is too old for
        /// today. "Open Dayline on your iPhone".
        case openPhone
        /// Signed out on the iPhone, or its sample data: "Sign in on your iPhone".
        case signIn
        /// The account's day.
        case day(Day)
    }

    /// One entry of the complication's timeline.
    public struct Entry: Hashable, Sendable {
        /// From when it shows.
        public var date: Date
        public var display: Display

        public init(date: Date, display: Display) {
            self.date = date
            self.display = display
        }
    }

    /// A task due at a time, and when the Smart Stack should offer its card.
    public struct RelevantTask: Hashable, Sendable {
        public var item: Item
        public var dueAt: Date
        /// ``relevanceMargin`` before to ``relevanceMargin`` after ``dueAt``.
        public var interval: DateInterval
    }

    public var version: Int
    public var status: Status
    public var source: Source
    /// The account's day start in minutes after midnight (``TodaySnapshot/dayStartMinutes``);
    /// `nil` is midnight.
    public var dayStartMinutes: Int?
    /// The account's days from the one it was made on, consecutive; empty unless ``status``
    /// is ``Status/ready`` or when the iPhone's snapshot no longer covers that day.
    public var days: [Day]

    /// The complication snapshot of the Today list at `now`.
    /// - Parameters:
    ///   - snapshot: the latest snapshot from the iPhone, as received (``WatchTodayStore/snapshot``).
    ///   - queue: the Watch's own changes (``WatchTodayStore/queue``): a task completed on the
    ///     Watch leaves the count at once.
    ///   - now: the Watch's time.
    public init(snapshot: TodaySnapshot, queue: WatchCommandQueue, now: Date, calendar: Calendar) {
        version = Self.schemaVersion
        source = Source(generatedAt: snapshot.generatedAt, order: snapshot.order)
        dayStartMinutes = snapshot.dayStartMinutes
        if snapshot.isPlaceholder {
            status = .waitingForPhone
        } else if snapshot.isSignedOut {
            status = .signedOut
        } else if snapshot.accountKey == TodaySnapshot.fixturesAccountKey {
            status = .demo
        } else {
            status = .ready
        }
        days = status == .ready ? Self.days(of: snapshot, queue: queue, now: now, calendar: calendar) : []
    }

    /// Today's list at `now`, and each later covered day's at its start.
    private static func days(
        of snapshot: TodaySnapshot, queue: WatchCommandQueue, now: Date, calendar: Calendar
    ) -> [Day] {
        let context = snapshot.dayContext(at: now, in: calendar)
        let today = context.today
        let covered = snapshot.coveredThrough ?? context.day(of: snapshot.generatedAt)
        let last = min(covered, today.adding(days: maximumDayCount - 1))
        guard today <= last else { return [] }
        return (0...today.days(until: last)).compactMap { offset -> Day? in
            let day = today.adding(days: offset)
            guard let moment = offset == 0 ? now : context.start(of: day) else { return nil }
            let content = WatchTodayContent(
                snapshot: snapshot.rebucketed(now: moment, calendar: calendar), queue: queue, now: moment,
                calendar: calendar)
            let open = (content.overdue + content.today + content.evening).filter { !$0.isCompleted }
            let items = open.map { row -> Item in
                var dueAt: Date?
                if case let .today(at) = row.due { dueAt = at }
                return Item(id: row.id, title: row.item.title, isOverdue: row.item.isOverdue, dueAt: dueAt)
            }
            let scheduled = items.filter { $0.dueAt != nil }
                .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
            return Day(
                day: day, openCount: open.count + content.hiddenCount, next: Array(items.prefix(maximumNextCount)),
                scheduled: Array(scheduled.prefix(maximumScheduledCount)))
        }
    }

    // MARK: - Reading

    /// The account's day at `date` in `calendar` by the day start the snapshot carries.
    public func dayContext(at date: Date, in calendar: Calendar) -> DayContext {
        DayContext(at: date, calendar: calendar, dayStartMinutes: dayStartMinutes ?? 0)
    }

    /// What a complication shows at `date` on the Watch's clock.
    public func display(at date: Date, calendar: Calendar) -> Display {
        switch status {
        case .waitingForPhone: return .openPhone
        case .signedOut, .demo: return .signIn
        case .ready: break
        }
        guard let first = days.first else { return .openPhone }
        let day = dayContext(at: date, in: calendar).today
        // A clock set back before the day it was made on: that day is the best there is.
        if day < first.day { return .day(first) }
        return days.first { $0.day == day }.map(Display.day) ?? .openPhone
    }

    /// The complication's timeline made at `now`: what it shows now, then an entry at the start
    /// of each later day it has (the account's day start), and one at the start of the first day
    /// it does not have, which says to open the iPhone. One entry when there is nothing to show.
    public func entries(now: Date, calendar: Calendar) -> [Entry] {
        let current = Entry(date: now, display: display(at: now, calendar: calendar))
        guard status == .ready, case let .day(shown) = current.display, let last = days.last else { return [current] }
        let context = dayContext(at: now, in: calendar)
        var entries = [current]
        for day in days where day.day > shown.day {
            guard let start = context.start(of: day.day), start > now else { continue }
            entries.append(Entry(date: start, display: .day(day)))
        }
        if let end = context.start(of: last.day.adding(days: 1)), end > now {
            entries.append(Entry(date: end, display: .openPhone))
        }
        return entries
    }

    /// The open tasks due at a time whose card the Smart Stack may still offer at `now`, earliest
    /// first: from ``relevanceMargin`` before their time to as long after it.
    public func relevantTasks(now: Date, calendar: Calendar) -> [RelevantTask] {
        guard status == .ready else { return [] }
        return days.flatMap(\.scheduled).compactMap { item -> RelevantTask? in
            guard let dueAt = item.dueAt else { return nil }
            let interval = DateInterval(
                start: dueAt.addingTimeInterval(-Self.relevanceMargin), end: dueAt.addingTimeInterval(Self.relevanceMargin))
            guard interval.end > now else { return nil }
            return RelevantTask(item: item, dueAt: dueAt, interval: interval)
        }
    }

    /// The task a Smart Stack card was made for, found again by its ID and time: `nil` once it
    /// was completed or moved to another time.
    public func scheduledItem(id: TaskID, dueAt: Date) -> Item? {
        guard status == .ready else { return nil }
        return days.lazy.flatMap(\.scheduled).first { $0.id == id && $0.dueAt == dueAt }
    }

    /// Whether to write this over `stored`: not when it shows the same, and not when `stored`
    /// was made from a newer snapshot by the Watch's rule (``TodaySnapshot/supersedes(_:now:)``).
    /// Made from the same snapshot, it differs by the Watch's own changes or the day, and is
    /// written.
    func replaces(_ stored: WatchComplicationSnapshot?, now: Date) -> Bool {
        guard let stored else { return true }
        guard self != stored else { return false }
        return source == stored.source || source.supersedes(stored.source, now: now)
    }
}

extension TodaySnapshot {
    /// The account key of the iPhone app's sample data (the fixtures; App/Shared/SignIn,
    /// `AppAccounts`). Its tasks never reach the complications.
    public static let fixturesAccountKey = "fixtures"
}

/// The file of a ``WatchComplicationSnapshot``: the Watch app writes it, the complication
/// extension reads it. In the Watch's App Group folder (`complication.json`).
public struct WatchComplicationFile: Sendable {
    private let storage: any WatchBridgeStorage

    public init(storage: any WatchBridgeStorage) {
        self.storage = storage
    }

    /// The stored snapshot; `nil` when there is none, it does not decode or is of another
    /// version.
    public func read() -> WatchComplicationSnapshot? {
        storage.loadValue(WatchComplicationSnapshot.self).flatMap {
            $0.version == WatchComplicationSnapshot.schemaVersion ? $0 : nil
        }
    }

    /// Writes `snapshot` unless the stored one shows the same or was made from a newer
    /// snapshot (``WatchComplicationSnapshot/replaces(_:now:)``).
    /// - Returns: `true` when the file changed: the complications should reload.
    @discardableResult
    public func update(to snapshot: WatchComplicationSnapshot, now: Date) -> Bool {
        guard snapshot.replaces(read(), now: now) else { return false }
        return storage.saveValue(snapshot)
    }
}
