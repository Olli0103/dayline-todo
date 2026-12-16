import Foundation
import OpenTodoModel

// Messages shared by the iPhone app and the Watch app (docs/architecture.md, "Watch").
// Every message travels inside a versioned ``WatchEnvelope`` (WatchSchema.swift); the
// WatchConnectivity calls themselves live in the apps (App/iOS/WatchLink, Watch/Connectivity).
//
// | Direction      | Mechanism                                       | Message                       |
// |----------------|-------------------------------------------------|-------------------------------|
// | iPhone → Watch | updateApplicationContext (latest wins)          | TodaySnapshot                 |
// | Watch → iPhone | transferUserInfo, plus sendMessage if reachable | WatchCommandBatch (in order)  |
// | iPhone → Watch | transferUserInfo, plus sendMessage if reachable | Ack                           |

/// The latest Today list for the Watch. Kept small: application context has a size
/// limit, so the item count is capped and only the fields the Watch shows are sent.
///
/// Contents: the open Overdue and Today tasks (built on the iPhone, ``Item/isOverdue``
/// from the iPhone's clock), followed by Today's tasks *completed today* with
/// ``Item/isCompleted`` set, so a completed row stays visible instead of vanishing:
/// completions made on the Watch, the iPhone or the Mac (the Repository's "completed
/// today" query, issue #75), the most recent ones when there are more than fit.
///
/// The Watch re-buckets with its own clock (``rebucketed(now:calendar:)``), so a
/// snapshot from before the day turned shows yesterday's Today tasks as overdue. The day
/// turns at the account's day start (``dayStartMinutes``), as on the iPhone.
///
/// The account (issue #149): ``accountKey`` names the account the snapshot is from, and a
/// snapshot with ``signedOut`` says the iPhone app is signed out (``signedOut(at:)``). The
/// Watch drops what it kept for another account when either arrives
/// (``WatchCommandQueue/discardChanges(notFor:now:)``).
///
/// Fields added after the first release (``appliedCommandIDs``, ``dayStartMinutes``,
/// ``accountKey``, ``signedOut``, ``Item/deadline``, ``Item/completedAt``,
/// ``Item/priority``, ``Item/isEvening``) are optional on the wire: an older Watch ignores
/// their keys, and a newer Watch reads a missing key from an older iPhone as `nil`
/// (``WatchSchema``).
public struct TodaySnapshot: Hashable, Sendable, Codable {
    /// The most items a snapshot carries, completed ones included.
    public static let maximumItemCount = 50
    /// The most completed items a snapshot carries.
    public static let maximumCompletedItemCount = 10

    /// When the iPhone built this snapshot ("Updated 14:02" on the Watch).
    public var generatedAt: Date
    /// Open overdue items first, then today's, then completed ones; at most
    /// ``maximumItemCount``.
    public var items: [Item]
    /// How many open tasks Today had in total, including those cut off.
    public var totalCount: Int
    /// IDs of Watch commands the iPhone had applied when it built this snapshot (the
    /// most recent ones, at most ``maximumAppliedCommandCount``). The Watch stops
    /// overlaying its own copy of those changes: the snapshot shows their effect, and
    /// anything changed on the iPhone since. Optional on the wire.
    public var appliedCommandIDs: [CommandID]

    /// The most applied command IDs a snapshot carries.
    public static let maximumAppliedCommandCount = 50

    /// The account's day start (`user_prefs.day_start`) in minutes after midnight
    /// (0…360), as the iPhone applies it to its Today list
    /// (`UserPreferences.dayStartMinutes`): a time before it still belongs to the previous
    /// day. `nil` means midnight, which is what an iPhone app from before issue #113
    /// sends (optional on the wire). A value outside 0…360 is read as `nil`.
    public var dayStartMinutes: Int?

    /// The latest day start a snapshot accepts: 06:00, the latest `user_prefs.day_start`.
    public static let maximumDayStartMinutes = 6 * 60

    /// The account the snapshot is from (issue #149): an opaque key the iPhone app uses for
    /// the signed-in account (its random local account ID), never the server address or
    /// the user name. The Watch tags the changes it makes with it, so the iPhone never
    /// applies them to another account. `nil` from an iPhone app from before issue #149,
    /// and in ``signedOut(at:)`` (optional on the wire). An empty key is read as `nil`.
    public var accountKey: String?

    /// `true` when the iPhone app is signed out (``signedOut(at:)``, issue #149): the Watch
    /// shows "Signed out on iPhone", drops the changes it kept and takes no new ones.
    /// Encoded only when `true`; missing means signed in, or an older iPhone app.
    public var signedOut: Bool?

    public init(
        generatedAt: Date, items: [Item], totalCount: Int? = nil, appliedCommandIDs: [CommandID] = [],
        dayStartMinutes: Int? = nil, accountKey: String? = nil, signedOut: Bool = false
    ) {
        self.generatedAt = generatedAt
        self.items = Array(items.prefix(Self.maximumItemCount))
        let openCount = self.items.count { !$0.isCompleted }
        self.totalCount = max(totalCount ?? openCount, openCount)
        self.appliedCommandIDs = Array(appliedCommandIDs.suffix(Self.maximumAppliedCommandCount))
        self.dayStartMinutes = dayStartMinutes.flatMap {
            (0...Self.maximumDayStartMinutes).contains($0) ? $0 : nil
        }
        self.accountKey = accountKey.flatMap { $0.isEmpty ? nil : $0 }
        self.signedOut = signedOut ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, items, totalCount, appliedCommandIDs, dayStartMinutes, accountKey, signedOut
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            generatedAt: try container.decode(Date.self, forKey: .generatedAt),
            items: try container.decode([Item].self, forKey: .items),
            totalCount: try container.decode(Int.self, forKey: .totalCount),
            appliedCommandIDs: try container.decodeIfPresent([CommandID].self, forKey: .appliedCommandIDs) ?? [],
            dayStartMinutes: try container.decodeIfPresent(Int.self, forKey: .dayStartMinutes),
            accountKey: try container.decodeIfPresent(String.self, forKey: .accountKey),
            signedOut: try container.decodeIfPresent(Bool.self, forKey: .signedOut) ?? false
        )
    }

    /// A snapshot of the iPhone's Today buckets, plus `completed` items (at most
    /// ``maximumCompletedItemCount``; the rest of the room goes to open tasks). The tasks
    /// of ``TodayBuckets/evening`` are marked ``Item/isEvening``.
    public init(
        generatedAt: Date, buckets: TodayBuckets, completed: [Item] = [], appliedCommandIDs: [CommandID] = [],
        dayStartMinutes: Int? = nil, accountKey: String? = nil
    ) {
        let done = completed.prefix(Self.maximumCompletedItemCount).map { item in
            var item = item
            item.isCompleted = true
            return item
        }
        let open =
            buckets.overdue.map { Item($0, isOverdue: true) }
            + buckets.today.map { Item($0, isOverdue: false) }
            + buckets.evening.map { Item($0, isOverdue: false, isEvening: true) }
        let items = Array(open.prefix(Self.maximumItemCount - done.count)) + done
        self.init(
            generatedAt: generatedAt, items: items, totalCount: buckets.count, appliedCommandIDs: appliedCommandIDs,
            dayStartMinutes: dayStartMinutes, accountKey: accountKey)
    }

    /// The snapshot of a Watch that has never heard from the iPhone.
    public static let none = TodaySnapshot(generatedAt: .distantPast, items: [])

    /// What the iPhone app sends while it is signed out (issue #149): no tasks, no account,
    /// ``signedOut``. A newer Watch shows "Signed out on iPhone" and drops the previous
    /// account's changes; an older Watch shows an empty Today instead of the previous
    /// account's list.
    public static func signedOut(at date: Date) -> TodaySnapshot {
        TodaySnapshot(generatedAt: date, items: [], signedOut: true)
    }

    /// `true` for ``none``: no snapshot from the iPhone has arrived yet.
    public var isPlaceholder: Bool { generatedAt == .distantPast && items.isEmpty && !isSignedOut }

    /// `true` when the iPhone app is signed out (``signedOut``).
    public var isSignedOut: Bool { signedOut ?? false }

    /// Which account the iPhone app had open when it built this snapshot.
    public var phoneAccount: WatchPhoneAccount {
        if isSignedOut { return .signedOut }
        if let accountKey { return .account(accountKey) }
        return .unknown
    }

    /// How many open items the snapshot carries.
    public var openItemCount: Int { items.count { !$0.isCompleted } }

    /// Open Today tasks that did not fit ("12 more on iPhone").
    public var hiddenCount: Int { max(0, totalCount - openItemCount) }

    /// `true` when some of Today's tasks did not fit.
    public var isTruncated: Bool { hiddenCount > 0 }

    /// `true` when two snapshots show the same thing (only ``generatedAt`` may differ).
    public func hasSameContent(as other: TodaySnapshot) -> Bool {
        items == other.items && totalCount == other.totalCount && appliedCommandIDs == other.appliedCommandIDs
            && dayStartMinutes == other.dayStartMinutes && accountKey == other.accountKey
            && signedOut == other.signedOut
    }

    // MARK: The account's day

    /// The day start the snapshot carries as the shared rule (``DayStart``; `nil` is
    /// midnight), the rule of the iPhone's Today list (`LiveRepository`).
    public var dayStart: DayStart { DayStart(minutes: dayStartMinutes ?? 0) }

    /// `date` moved back by the day start on the wall clock (``DayStart/accountTime(_:in:)``):
    /// an instant whose calendar day in `calendar` is the account's day at `date`. With
    /// 04:30, 02:00 on Thursday still belongs to Wednesday.
    public func accountTime(_ date: Date, in calendar: Calendar) -> Date {
        dayStart.accountTime(date, in: calendar)
    }

    /// The account's day at `date` in `calendar` (``DayStart/day(of:in:)``).
    public func accountDay(_ date: Date, in calendar: Calendar) -> CalendarDay {
        dayStart.day(of: date, in: calendar)
    }

    /// When the account's `day` begins: `day` at the day start on the wall clock.
    public func start(of day: CalendarDay, in calendar: Calendar) -> Date? {
        dayStart.start(of: day, in: calendar)
    }

    /// This snapshot as the Watch shows it at `now` in `calendar`, on the account's day (it
    /// turns at ``dayStartMinutes``, at midnight without one):
    /// - overdue is recomputed from each due date and deadline, so once the day turned
    ///   yesterday's Today tasks move to Overdue (tasks that became due today come with the
    ///   next snapshot);
    /// - open tasks that are not due by today are dropped (only possible after a
    ///   time-zone change);
    /// - completed tasks are kept only on the day they were completed;
    /// - ``Item/isEvening`` and ``Item/priority`` are kept. An evening task that became
    ///   overdue is listed under Overdue, as on the iPhone ("A task in Earlier stays in
    ///   Earlier").
    public func rebucketed(now: Date, calendar: Calendar) -> TodaySnapshot {
        let now = accountTime(now, in: calendar)
        let today = CalendarDay(now, in: calendar)
        var result = self
        result.items = items.compactMap { original in
            var item = original
            if item.due != nil || item.deadline != nil {
                // The item's hard dates as an open task (WP-27b: a deadline today keeps a task
                // in Today, a passed one makes it overdue). Without either (a started task),
                // the iPhone's bucket stays until the next snapshot.
                let probe = TaskItem(
                    id: item.id, title: "", due: item.due, deadline: item.deadline,
                    createdAt: Date(timeIntervalSince1970: 0))
                let bucket = TodayBucketing.bucket(for: probe, now: now, calendar: calendar)
                if bucket == .upcoming, !item.isCompleted { return nil }
                item.isOverdue = bucket == .overdue
            }
            let completedDay = item.completedAt.map { accountDay($0, in: calendar) }
            if item.isCompleted, let completedDay, completedDay != today { return nil }
            return item
        }
        return result
    }

    /// One task row on the Watch.
    public struct Item: Hashable, Sendable, Codable, Identifiable {
        public var id: TaskID
        public var title: String
        /// See ``Due`` (wire format per server-contract.md).
        public var due: Due?
        /// The task's deadline (WP-27b; optional on the wire, so older peers still read
        /// the item). Lets ``TodaySnapshot/rebucketed(now:calendar:)`` keep a task that a
        /// deadline brought into Today.
        public var deadline: CalendarDay?
        /// Overdue is always shown with text on the Watch, never by colour alone.
        public var isOverdue: Bool
        public var isCompleted: Bool
        /// When the task was completed, for completed items (optional on the wire).
        public var completedAt: Date?
        /// The task's priority, 1 (highest) to 4 (``TaskItem/defaultPriority``, "no
        /// priority"), from ``TaskItem/priority`` (issue #113; optional on the wire). `nil`
        /// from an older iPhone; the Watch reads it as 4 (``priorityLevel``).
        public var priority: Int?
        /// `true` when the iPhone lists the task in This Evening (``TodayBuckets/evening``;
        /// issue #113, optional on the wire). `nil` from an older iPhone, read as `false`
        /// (``isInEvening``).
        public var isEvening: Bool?

        public init(
            id: TaskID,
            title: String,
            due: Due?,
            isOverdue: Bool,
            isCompleted: Bool = false,
            completedAt: Date? = nil,
            deadline: CalendarDay? = nil,
            priority: Int? = nil,
            isEvening: Bool? = nil
        ) {
            self.id = id
            self.title = title
            self.due = due
            self.deadline = deadline
            self.isOverdue = isOverdue
            self.isCompleted = isCompleted
            self.completedAt = isCompleted ? completedAt : nil
            self.priority = priority
            self.isEvening = isEvening
        }

        /// The row of `task`, with its priority; `isEvening` when the iPhone lists it in
        /// This Evening.
        public init(_ task: TaskItem, isOverdue: Bool, isEvening: Bool = false) {
            self.init(
                id: task.id,
                title: task.title,
                due: task.due,
                isOverdue: isOverdue,
                isCompleted: task.isCompleted,
                completedAt: task.completedAt,
                deadline: task.deadline,
                priority: task.priority,
                isEvening: isEvening
            )
        }

        /// The priority the Watch shows: ``priority``, or 4 ("no priority") when the
        /// iPhone sent none; limited to 1…4.
        public var priorityLevel: Int {
            min(max(priority ?? TaskItem.defaultPriority, 1), TaskItem.defaultPriority)
        }

        /// Whether the Watch lists the item under This Evening (unless it is overdue).
        public var isInEvening: Bool { isEvening ?? false }
    }
}

/// Which account the iPhone app has open, as its latest snapshot tells the Watch
/// (issue #149).
public enum WatchPhoneAccount: Hashable, Sendable {
    /// No snapshot yet, or one from an iPhone app from before issue #149: the Watch cannot
    /// tell, and its changes carry no account.
    case unknown
    /// The iPhone app is signed out.
    case signedOut
    /// The account with this opaque key (``TodaySnapshot/accountKey``).
    case account(String)

    /// The key the Watch tags a new change with; `nil` unless an account is known.
    public var key: String? {
        if case let .account(key) = self { return key }
        return nil
    }
}

/// A change made on the Watch, sent to the iPhone. The iPhone turns it into a normal
/// ``Command`` with the same ``id`` and ignores duplicate deliveries by that ID.
///
/// ``accountKey`` (issue #149, optional on the wire) is the account of the snapshot the
/// Watch showed when the change was made. The iPhone applies a change only to that
/// account; one without a key (made before the Watch knew an account, or by a Watch app
/// from before issue #149) goes to the account that is open.
public struct WatchCommand: Hashable, Sendable, Codable, Identifiable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case complete
        case uncomplete
        case createFromDictation
    }

    /// The data of a command. Its case always matches ``WatchCommand/kind``.
    public enum Payload: Hashable, Sendable, Codable {
        /// For `complete` and `uncomplete`.
        case task(TaskID)
        /// For `createFromDictation`: the dictated title and the task ID generated on
        /// the Watch, so the Watch can show the new row before the iPhone answers.
        /// The task always goes to Inbox (no project picker on the Watch).
        case dictation(taskID: TaskID, title: String)
    }

    /// Generated once on the Watch, stable across retries. Becomes the Command ID.
    public let id: CommandID
    public let kind: Kind
    public let payload: Payload
    /// When the user acted on the Watch (used as the completion and creation time).
    public let issuedAt: Date
    /// The account the change is for (``TodaySnapshot/accountKey``); `nil` when the Watch
    /// knew none. An empty key is read as `nil`.
    public let accountKey: String?
    /// For `createFromDictation` (issue #350, optional on the wire): the date and time the
    /// dictated words name, and the title without them. The payload's title stays the
    /// whole dictated line, so an iPhone app from before this field saves every word as
    /// the title and loses nothing; one that knows it saves this title with this due
    /// date. `nil` when the words name none, and for every other kind.
    public let recognised: WatchDictation.Recognised?

    private init(
        id: CommandID, kind: Kind, payload: Payload, issuedAt: Date, accountKey: String?,
        recognised: WatchDictation.Recognised? = nil
    ) {
        self.id = id
        self.kind = kind
        self.payload = payload
        self.issuedAt = issuedAt
        self.accountKey = accountKey.flatMap { $0.isEmpty ? nil : $0 }
        self.recognised = kind == .createFromDictation ? recognised.flatMap { $0.isUsable ? $0 : nil } : nil
    }

    public static func complete(
        _ taskID: TaskID, id: CommandID = .generate(), issuedAt: Date = Date(), accountKey: String? = nil
    ) -> WatchCommand {
        WatchCommand(id: id, kind: .complete, payload: .task(taskID), issuedAt: issuedAt, accountKey: accountKey)
    }

    public static func uncomplete(
        _ taskID: TaskID, id: CommandID = .generate(), issuedAt: Date = Date(), accountKey: String? = nil
    ) -> WatchCommand {
        WatchCommand(id: id, kind: .uncomplete, payload: .task(taskID), issuedAt: issuedAt, accountKey: accountKey)
    }

    public static func createFromDictation(
        title: String,
        taskID: TaskID = .generate(),
        id: CommandID = .generate(),
        issuedAt: Date = Date(),
        accountKey: String? = nil,
        recognised: WatchDictation.Recognised? = nil
    ) -> WatchCommand {
        WatchCommand(
            id: id,
            kind: .createFromDictation,
            payload: .dictation(taskID: taskID, title: title),
            issuedAt: issuedAt,
            accountKey: accountKey,
            recognised: recognised
        )
    }

    /// The title the dictated task gets: without the words of a recognised date
    /// (``recognised``), else as dictated. `nil` for other kinds.
    public var dictatedTitle: String? {
        guard case let .dictation(_, title) = payload else { return nil }
        return recognised?.title ?? title
    }

    /// An unassigned change cannot be applied by any account.
    public func belongs(toAccount key: String) -> Bool { accountKey == key }

    var fitsWireLimits: Bool {
        guard issuedAt >= .distantPast, issuedAt <= .distantFuture else { return false }
        let ids = [id.rawValue, taskID.rawValue, accountKey ?? ""]
        guard ids.allSatisfy({ $0.utf8.count <= WatchSchema.maximumIdentifierBytes }) else { return false }
        if case let .dictation(_, title) = payload { return WatchSchema.permitsTitle(title) }
        return true
    }

    /// The task this command is about.
    public var taskID: TaskID {
        switch payload {
        case let .task(id), let .dictation(id, _): id
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, payload, issuedAt, accountKey, recognised
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(CommandID.self, forKey: .id)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let payload = try container.decode(Payload.self, forKey: .payload)
        let issuedAt = try container.decode(Date.self, forKey: .issuedAt)
        let accountKey = try container.decodeIfPresent(String.self, forKey: .accountKey)
        let matches =
            switch (kind, payload) {
            case (.complete, .task), (.uncomplete, .task), (.createFromDictation, .dictation): true
            default: false
            }
        guard matches else {
            throw DecodingError.dataCorruptedError(
                forKey: .payload,
                in: container,
                debugDescription: "Payload does not match kind \(kind.rawValue)"
            )
        }
        // A recognition this build cannot read is left out: the whole line is the title.
        let recognised = (try? container.decodeIfPresent(WatchDictation.Recognised.self, forKey: .recognised)) ?? nil
        self.init(
            id: id, kind: kind, payload: payload, issuedAt: issuedAt, accountKey: accountKey, recognised: recognised)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(payload, forKey: .payload)
        try container.encode(issuedAt, forKey: .issuedAt)
        try container.encodeIfPresent(accountKey, forKey: .accountKey)
        try container.encodeIfPresent(recognised, forKey: .recognised)
    }
}

/// A bounded batch of Watch commands, oldest first. Each batch starts with the oldest
/// eligible unconfirmed command and advances as the iPhone acknowledges commands.
public struct WatchCommandBatch: Hashable, Sendable, Codable {
    public var commands: [WatchCommand]

    public init(_ commands: [WatchCommand]) {
        self.commands = commands
    }

    private enum CodingKeys: CodingKey { case commands }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var payloads = try container.nestedUnkeyedContainer(forKey: .commands)
        var commands: [WatchCommand] = []
        while !payloads.isAtEnd {
            guard commands.count < WatchSchema.maximumCommandCount else {
                throw DecodingError.dataCorrupted(.init(codingPath: payloads.codingPath, debugDescription: "Batch limit"))
            }
            let command = try payloads.decode(WatchCommand.self)
            guard command.fitsWireLimits else {
                throw DecodingError.dataCorrupted(.init(codingPath: payloads.codingPath, debugDescription: "Command limit"))
            }
            commands.append(command)
        }
        self.commands = commands
    }
}

/// The iPhone's acknowledgement of a ``WatchCommand``.
///
/// For every command the iPhone sends `received` first, once the command is stored in
/// its Repository, and later at most one final stage: `synced` once the Repository
/// reports the server's confirmation, or `rejected`. `failed` may come in between and
/// be followed by `synced` after a retry on the iPhone. Acks can arrive twice or out of
/// order across channels; the Watch handles that (``WatchCommandQueue/transition(from:on:)``).
public struct Ack: Hashable, Sendable, Codable {
    public enum Stage: String, Hashable, Sendable, Codable, CaseIterable {
        /// The iPhone stored the command ("Sent to iPhone").
        case received
        /// The server confirmed the change ("Synced").
        case synced
        /// Syncing failed; the change is kept on the iPhone ("Not synced").
        case failed
        /// The change was refused for good: by the server, or by the iPhone because it
        /// no longer fits the task (for example the task was deleted). Final.
        case rejected
    }

    /// The ``WatchCommand/id`` this acknowledges.
    public var id: CommandID
    public var stage: Stage
    /// Why syncing failed, for `failed` (for example "Sign in again on iPhone").
    public var failure: AppError?
    /// The reason code of a `rejected` stage (`forbidden`, `invalid`, `not_found`, …).
    public var reason: String?

    public init(id: CommandID, stage: Stage, failure: AppError? = nil, reason: String? = nil) {
        self.id = id
        self.stage = stage
        self.failure = stage == .failed ? failure : nil
        self.reason = stage == .rejected ? reason : nil
    }

    public static func received(_ id: CommandID) -> Ack { Ack(id: id, stage: .received) }
    public static func synced(_ id: CommandID) -> Ack { Ack(id: id, stage: .synced) }
    /// A Watch app from before ``AppError/certificate`` could not decode an ack that names
    /// it and would never learn the outcome, so it goes out as `offline`, which that
    /// failure was called until then.
    public static func failed(_ id: CommandID, _ error: AppError) -> Ack {
        Ack(id: id, stage: .failed, failure: error == .certificate ? .offline : error)
    }
    public static func rejected(_ id: CommandID, reason: String) -> Ack {
        Ack(id: id, stage: .rejected, reason: reason)
    }

    /// The sync state the Watch shows for the acknowledged command.
    /// Before any ack, the Watch shows ``SyncState/savedOnWatch``. A `failed` ack
    /// without a reason is a malformed message and maps to ``AppError/contract(serverVersion:minimumVersion:)``.
    public var syncState: SyncState {
        switch stage {
        case .received: .sentToPhone
        case .synced: .synced
        case .failed: .failed(failure ?? .contract())
        case .rejected: .rejected(reason: reason ?? "")
        }
    }
}

/// Encodes and decodes Watch messages as JSON `Data`, the form carried inside a
/// ``WatchEnvelope``. Both apps must use this coder.
public enum WatchMessageCoder {
    public static func encode<Message: Encodable>(_ message: Message) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(message)
    }

    public static func decode<Message: Decodable>(_ type: Message.Type, from data: Data) throws -> Message {
        let decoder = JSONDecoder()
        return try decoder.decode(type, from: data)
    }
}
