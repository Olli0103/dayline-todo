import Foundation
import OpenTodoModel

/// Query rules shared by every ``LocalStore`` implementation, so both return the same
/// results.
enum QueryLogic {
    // MARK: Sync state

    /// The UI sync state of a task from the statuses of its outbox ops, in outbox
    /// order: the latest failure, else the latest refusal, else not synced while any
    /// op is pending, else synced.
    ///
    /// The ops of the task's reminders count as the task's own (issue #22): a reminder
    /// has no row of its own in a list, so a refused or failed reminder change would
    /// otherwise show nowhere (docs/design.md, "Nothing is lost silently").
    static func syncState(from statuses: [PendingOpStatus]) -> SyncState {
        var failed: AppError?
        var rejected: String?
        var pending = false
        for status in statuses {
            switch status {
            case .pending: pending = true
            case let .failed(error): failed = error
            case let .rejected(reason): rejected = reason
            }
        }
        if let failed { return .failed(failed) }
        if let rejected { return .rejected(reason: rejected) }
        return pending ? .notSynced : .synced
    }

    /// Outbox counts. A change is a command; an op without a command counts alone.
    static func summary(
        of ops: some Sequence<(commandID: CommandID?, opID: OpID, status: PendingOpStatus)>,
        lastSyncedAt: Date?
    ) -> OutboxSummary {
        var pending = Set<String>()
        var failed = Set<String>()
        var rejected = Set<String>()
        var sendable = 0
        for op in ops {
            let key = op.commandID.map { "c:" + $0.rawValue } ?? "o:" + op.opID.rawValue
            switch op.status {
            case .pending:
                pending.insert(key)
                sendable += 1
            case .failed:
                pending.insert(key)
                failed.insert(key)
            case .rejected:
                rejected.insert(key)
            }
        }
        return OutboxSummary(
            pendingChangeCount: pending.count,
            failedChangeCount: failed.count,
            rejectedChangeCount: rejected.count,
            sendableOpCount: sendable,
            lastSyncedAt: lastSyncedAt
        )
    }

    // MARK: Today

    /// The latest stored due date that can land in Today or Overdue for a viewer.
    /// A zoned due converted to the viewer's zone moves by at most two calendar days
    /// (UTC−12 to UTC+14), so a candidate window of today + 2 is enough; the exact
    /// bucketing is then done by ``TodayBucketing``.
    static func latestTodayCandidate(now: Date, calendar: Calendar) -> CalendarDay {
        CalendarDay(now, in: calendar).adding(days: 2)
    }

    /// The SQL store's Today candidate condition on one task: a stored due date, a
    /// deadline or a start date (not Someday) on or before `latest`. Deadlines and start
    /// dates are floating, so this is a superset; ``TodayBucketing`` decides exactly.
    static func isTodayCandidate(_ task: TaskItem, latest: CalendarDay) -> Bool {
        if let due = task.due, due.date <= latest { return true }
        if let deadline = task.deadline, deadline <= latest { return true }
        if let start = task.start?.day, start <= latest { return true }
        return false
    }

    // MARK: Upcoming

    /// A lower bound for the stored due dates that can land in Upcoming for a viewer.
    /// A zoned due moves by at most two calendar days in the viewer's zone (see
    /// ``latestTodayCandidate(now:calendar:)``), so an earlier stored date is never
    /// after today. The exact grouping is then done by ``UpcomingGrouping``.
    static func earliestUpcomingCandidate(now: Date, calendar: Calendar) -> CalendarDay {
        CalendarDay(now, in: calendar).adding(days: -2)
    }

    /// The SQL store's Upcoming candidate condition on one task: a stored due date on or
    /// after `earliest`, or any deadline or start. ``UpcomingGrouping`` decides exactly.
    static func isUpcomingCandidate(_ task: TaskItem, earliest: CalendarDay) -> Bool {
        if let due = task.due, due.date >= earliest { return true }
        return task.deadline != nil || task.start != nil
    }

    // MARK: Search

    /// The words of `text`: maximal runs of letters and digits, as SQLite's
    /// `unicode61` tokenizer splits them.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// `text` without case and diacritics.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The query words, folded; empty for a blank query.
    static func searchTerms(_ text: String) -> [String] {
        words(fold(text))
    }

    /// `true` when every term is the start of a word in the title or the notes.
    static func matches(_ task: TaskItem, terms: [String]) -> Bool {
        guard !terms.isEmpty else { return false }
        let haystack = words(fold(task.title)) + words(fold(task.notes ?? ""))
        return terms.allSatisfy { term in haystack.contains { $0.hasPrefix(term) } }
    }

    /// An FTS5 query for `text`: every word as a quoted prefix term, all required.
    /// `nil` for a blank query. The words are not folded here: FTS5 folds them with
    /// the same tokenizer it used for the index.
    static func ftsQuery(_ text: String) -> String? {
        let terms = words(text)
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
            .joined(separator: " ")
    }

    /// Search order: open tasks first, then completed, each in list order.
    static func searchOrder(_ tasks: [TaskItem]) -> [TaskItem] {
        tasks.filter { !$0.isCompleted }.sortedForList() + tasks.filter(\.isCompleted).sortedForList()
    }
}

extension TaskItem {
    /// The task as every store keeps it: dates at millisecond precision.
    var normalizedForStorage: TaskItem {
        var task = self
        task.completedAt = completedAt?.millisecondPrecision
        task.deletedAt = deletedAt?.millisecondPrecision
        task.createdAt = createdAt.millisecondPrecision
        task.syncState = .synced
        return task
    }
}

extension ProjectSection {
    /// The section as every store keeps it: dates at millisecond precision.
    var normalizedForStorage: ProjectSection {
        var section = self
        section.deletedAt = deletedAt?.millisecondPrecision
        return section
    }
}

extension TaskLabel {
    /// The label as every store keeps it: dates at millisecond precision.
    var normalizedForStorage: TaskLabel {
        var label = self
        label.deletedAt = deletedAt?.millisecondPrecision
        return label
    }
}
