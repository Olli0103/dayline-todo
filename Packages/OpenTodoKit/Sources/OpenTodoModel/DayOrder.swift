import Foundation

/// A page that shows the day order (issue #390): Today or Upcoming. They share the list
/// (`today_manual_order`), and each has its own sort fields: "The sort fields of the day
/// order's page" are `<page>_sort_by` and `<page>_sort_dir` (upstream
/// web/src/lib/viewOrderMove.ts v1.15.0, `sortFields`; internal/sync/ops.go v1.15.0,
/// `user_prefs`: `upcoming_sort_by` has the "same values as today_sort_by").
public enum DayOrderPage: String, Hashable, Sendable, CaseIterable {
    case today
    case upcoming

    /// The page's `user_prefs` field for the order it shows.
    public var sortByField: String { "\(rawValue)_sort_by" }
    /// The page's `user_prefs` field for the order's direction.
    public var sortDirectionField: String { "\(rawValue)_sort_dir" }
}

/// The account's stored day order (issue #390): the `user_prefs` fields Today and
/// Upcoming read.
///
/// Upstream internal/sync/ops.go v1.15.0, `user_prefs`: `today_sort_by` ("due", …,
/// "position" (the day order); empty or unknown reads as "due"), `today_sort_dir` ("asc"
/// or "desc"; empty or unknown reads as "asc") and `today_manual_order` ("Task IDs placed
/// by hand in the day order Today and Upcoming share, in personal order; whole-list
/// last-writer-wins", at most 500 distinct IDs).
public struct DayOrderSettings: Hashable, Sendable {
    /// `today_sort_by` as stored.
    public var sortBy: String
    /// `today_sort_dir` as stored.
    public var sortDirection: String
    /// `today_manual_order` as stored: the IDs of the tasks placed by hand, in order.
    /// Today and Upcoming share it.
    public var order: [String]
    /// `upcoming_sort_by` as stored: Upcoming's own choice, with the values of ``sortBy``.
    public var upcomingSortBy: String
    /// `upcoming_sort_dir` as stored.
    public var upcomingSortDirection: String

    public init(
        sortBy: String = "", sortDirection: String = "", order: [String] = [], upcomingSortBy: String = "",
        upcomingSortDirection: String = ""
    ) {
        self.sortBy = sortBy
        self.sortDirection = sortDirection
        self.order = order
        self.upcomingSortBy = upcomingSortBy
        self.upcomingSortDirection = upcomingSortDirection
    }

    /// The settings as `page` reads them: ``sortBy`` and ``sortDirection`` are that
    /// page's (`today_…` or `upcoming_…`), with the shared ``order``. ``sort``,
    /// ``isDescending`` and ``isManual`` of the result are the page's.
    public func page(_ page: DayOrderPage) -> DayOrderSettings {
        switch page {
        case .today: self
        case .upcoming:
            DayOrderSettings(
                sortBy: upcomingSortBy, sortDirection: upcomingSortDirection, order: order,
                upcomingSortBy: upcomingSortBy, upcomingSortDirection: upcomingSortDirection)
        }
    }

    /// Nothing stored: Today in its due order.
    public static let none = DayOrderSettings()

    /// The value of `today_sort_by` that names the day order.
    public static let manualSort = "position"
    /// The value of `today_sort_dir` a move writes.
    public static let ascending = "asc"

    /// `true` while Today shows the day order ascending: sorted by "position", not
    /// descending (upstream web/src/lib/viewOrderMove.ts v1.15.0, `orderPatch`: `manual`).
    /// Under every other choice Today follows that choice (``sort``, ``isDescending``)
    /// until the first move by hand, which switches to the day order ascending, as the
    /// web app's first move does.
    public var isManual: Bool { sort == .manual && !isDescending }

    /// `today_sort_by` as Today reads it: an empty or unknown value, and one Today does
    /// not offer (a custom field, "urgency"), reads as the due order (upstream
    /// web/src/lib/listDisplay.ts v1.15.0, `listDisplayOf` with `listSortOptions('today')`).
    public var sort: DaySort { DaySort(rawValue: sortBy) ?? .due }

    /// `today_sort_dir` is "desc"; anything else reads as ascending.
    public var isDescending: Bool { sortDirection == "desc" }
}

/// The orders Today offers upstream (web/src/lib/listDisplay.ts v1.15.0,
/// `DAY_SORT_OPTIONS` and the day order "position"), by their stored `today_sort_by`.
public enum DaySort: String, Hashable, Sendable, CaseIterable {
    case due
    case priority
    case created
    case deadline
    case title
    /// The day order placed by hand (``DayOrder``).
    case manual = "position"
}

/// The day order Today and Upcoming share (issue #390; upstream
/// docs/arrange-built-in-views.md v1.15.0, "Arrange your day by hand", and OpenSpec change
/// day-manual-order). A port of upstream web/src/lib/viewOrder.ts and of `orderPatch` in
/// web/src/lib/viewOrderMove.ts (v1.15.0), so a move here stores the list the web app
/// would store:
///
/// - The order is one list of task IDs on the account's preferences, never a task's
///   `position`. Placed tasks come first, in the list's order; the others follow in the
///   due order.
/// - A move stores the page's new sequence up to its last placed task, so the tasks below
///   stay unplaced. A stored ID the page does not show now stays after the ID that came
///   before it while its task is open, and leaves otherwise.
/// - The first move under another order switches to the day order and seeds the list
///   with the rows through the moved task and its new neighbour, so nothing jumps.
/// - At most ``limit`` IDs; the moved task and its neighbour always stay.
public enum DayOrder {
    /// The most IDs a stored order holds; the server refuses more (upstream
    /// `MAX_VIEW_ORDER`, internal/sync/kinds.go `MaxManualOrder`).
    public static let limit = 500

    /// The ID of the account's `user_prefs` row.
    public static let preferencesID = "me"

    /// Where a moved task goes: right before or right after another task of the page.
    public enum Placement: Hashable, Sendable {
        case before(String)
        case after(String)

        /// The task the place is next to.
        public var anchor: String {
            switch self {
            case let .before(id), let .after(id): id
            }
        }
    }

    /// `rows`, one group of Today in its due order, in the account's chosen order
    /// (``DayOrderSettings/sort``, ``DayOrderSettings/isDescending``), as upstream's
    /// `dayOrder` and `compareTasks` order a group (web/src/lib/listGroups.ts,
    /// web/src/lib/views.ts v1.15.0):
    ///
    /// - due: the due order; descending reverses the due dates and times and keeps the
    ///   order among tasks due at the same moment.
    /// - manual: ``arranged(_:order:)``; descending is that order reversed.
    /// - priority: ascending lists the lowest priority first ("Priority 1 is the
    ///   highest: ascending lists p4 first, descending p1 first").
    /// - created: by creation time.
    /// - deadline: by deadline; "tasks without a deadline come last in either direction".
    /// - title: by title, ignoring case and accents.
    ///
    /// Ties stay in the due order.
    public static func sorted(_ rows: [TaskItem], by settings: DayOrderSettings) -> [TaskItem] {
        let descending = settings.isDescending
        switch settings.sort {
        case .manual:
            let placed = arranged(rows, order: settings.order)
            return descending ? placed.reversed() : placed
        case .due:
            guard descending else { return rows }
            var runs: [[TaskItem]] = []
            for task in rows {
                if let last = runs.last?.last, last.due == task.due {
                    runs[runs.count - 1].append(task)
                } else {
                    runs.append([task])
                }
            }
            return runs.reversed().flatMap { $0 }
        case .priority:
            // 1 is the highest priority.
            return stable(rows, descending: descending) { $0.priority > $1.priority ? -1 : $0.priority < $1.priority ? 1 : 0 }
        case .created:
            return stable(rows, descending: descending) {
                $0.createdAt < $1.createdAt ? -1 : $0.createdAt > $1.createdAt ? 1 : 0
            }
        case .title:
            return stable(rows, descending: descending) { a, b in
                switch a.title.compare(b.title, options: [.caseInsensitive, .diacriticInsensitive]) {
                case .orderedAscending: -1
                case .orderedDescending: 1
                case .orderedSame: 0
                }
            }
        case .deadline:
            let dated = stable(rows.filter { $0.deadline != nil }, descending: descending) { a, b in
                guard let x = a.deadline, let y = b.deadline else { return 0 }
                return x < y ? -1 : x > y ? 1 : 0
            }
            return dated + rows.filter { $0.deadline == nil }
        }
    }

    /// `rows` by `compare` (negative: the first goes first), reversed when `descending`;
    /// ties keep the order of `rows`.
    private static func stable(
        _ rows: [TaskItem], descending: Bool, _ compare: (TaskItem, TaskItem) -> Int
    ) -> [TaskItem] {
        let sign = descending ? -1 : 1
        return rows.enumerated()
            .sorted { a, b in
                let order = sign * compare(a.element, b.element)
                return order != 0 ? order < 0 : a.offset < b.offset
            }
            .map(\.element)
    }

    /// What a move writes: the new list, and whether Today switches to the day order
    /// (`today_sort_by` "position", `today_sort_dir` "asc") in the same change.
    public struct Patch: Hashable, Sendable {
        public var order: [String]
        public var switchesToManual: Bool

        public init(order: [String], switchesToManual: Bool) {
            self.order = order
            self.switchesToManual = switchesToManual
        }
    }

    /// `ids` with each ID once, the first time it appears.
    public static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// `shown` in the day order: the IDs `order` places first, in its order, then the
    /// others as they are (upstream `manualSequence`; `shown` is in the due order, which
    /// is this client's fallback for unplaced tasks).
    public static func sequence(_ shown: [String], order: [String]) -> [String] {
        let rank = rank(order)
        let ids = unique(shown)
        return ids.filter { rank[$0] != nil }.sorted { rank[$0, default: 0] < rank[$1, default: 0] }
            + ids.filter { rank[$0] == nil }
    }

    /// `tasks` (in the due order) in the day order, see ``sequence(_:order:)``.
    public static func arranged(_ tasks: [TaskItem], order: [String]) -> [TaskItem] {
        let rank = rank(order)
        guard tasks.contains(where: { rank[$0.id.rawValue] != nil }) else { return tasks }
        return tasks.filter { rank[$0.id.rawValue] != nil }
            .sorted { rank[$0.id.rawValue, default: 0] < rank[$1.id.rawValue, default: 0] }
            + tasks.filter { rank[$0.id.rawValue] == nil }
    }

    /// The place a step takes `id` to among `group`, its group's rows as shown (upstream
    /// `stepAnchor`); `nil` at the group's edge, for a task outside the group and for a
    /// drop (``ManualOrder/Step/index(_:)`` and the anchored steps, which the caller
    /// resolves itself).
    public static func placement(of id: String, in group: [String], _ step: ManualOrder.Step) -> Placement? {
        guard let index = group.firstIndex(of: id) else { return nil }
        return placement(at: index, count: group.count, step) { group[$0] }
    }

    /// ``placement(of:in:_:)`` for the row at `index` of a group of `count` rows, whose IDs
    /// `id` gives: for a caller that knows the place and need not search the group.
    public static func placement(
        at index: Int, count: Int, _ step: ManualOrder.Step, id: (Int) -> String
    ) -> Placement? {
        let last = count - 1
        switch step {
        case .up: return index > 0 ? .before(id(index - 1)) : nil
        case .down: return index < last ? .after(id(index + 1)) : nil
        case .top: return index > 0 ? .before(id(0)) : nil
        case .bottom: return index < last ? .after(id(last)) : nil
        case .index, .before, .after: return nil
        }
    }

    /// The place of a drop of `id` at `index` of `rows` (the list as shown, which still
    /// holds the task) among `group`, the rows the task may move among (itself included):
    /// before the first of them at or after the drop, else after the last one before it.
    /// `nil` when the group has no other row or the task is already there.
    public static func placement(of id: String, droppedAt index: Int, in rows: [String], group: [String]) -> Placement? {
        let others = rows.filter { $0 != id }
        let from = rows.firstIndex(of: id)
        let target = min(max(from.map { $0 < index ? index - 1 : index } ?? index, 0), others.count)
        let siblings = Set(group).subtracting([id])
        let place = group.firstIndex(of: id)
        if let next = others[target...].first(where: siblings.contains) {
            // Already right before it: nothing moves.
            if let place, place + 1 < group.count, group[place + 1] == next { return nil }
            return .before(next)
        }
        if let previous = others[..<target].last(where: siblings.contains) {
            if let place, place > 0, group[place - 1] == previous { return nil }
            return .after(previous)
        }
        return nil
    }

    /// What moving `moved` to `placement` writes (upstream `orderPatch` for the day
    /// order), or `nil` when nothing changes or the move is impossible.
    /// - Parameters:
    ///   - settings: The stored order and sort.
    ///   - shown: The IDs of the page's rows that take part in the day order (the day's
    ///     tasks, not Overdue), in display order.
    ///   - isOpen: Whether a stored ID the page does not show is an open task: it keeps
    ///     its place then, and is dropped otherwise.
    ///   - pins: The task comes from another group (a line in another day of Upcoming,
    ///     whose date is written with the place): "A task that changes group is pinned at
    ///     the line even where the sequence already agrees" (upstream `dropInDay`), so a
    ///     task never placed is stored through its row, where a plain move would write
    ///     nothing.
    public static func patch(
        _ settings: DayOrderSettings, shown: [String], moving moved: String, to placement: Placement,
        pins: Bool = false, isOpen: (String) -> Bool
    ) -> Patch? {
        let manual = settings.isManual
        let stored = unique(settings.order.filter { !$0.isEmpty })
        let visible = unique(shown)
        let sequence = manual ? sequence(visible, order: stored) : visible
        let anchor = placement.anchor
        guard anchor != moved, let movedIndex = sequence.firstIndex(of: moved),
            let anchorIndex = sequence.firstIndex(of: anchor)
        else { return nil }
        let onPage = Set(sequence)
        let hidden = stored.filter { !onPage.contains($0) }
        let alive = Set(hidden.filter(isOpen))
        let explicit = Set(stored)
        if manual {
            if let next = plan(
                sequence: sequence, stored: stored, moving: moved, to: placement, keep: alive.contains,
                explicit: explicit)
            {
                return Patch(order: next, switchesToManual: false)
            }
            // "The drop already agrees with the fallback sequence. Pin it anyway" (upstream
            // `orderPatch`): the rows through the moved task, then the other placements.
            guard pins, !stored.contains(moved) else { return nil }
            let through = Array(sequence[...movedIndex])
            let placed = Set(through)
            let pinned = through + stored.filter { !placed.contains($0) && (onPage.contains($0) || alive.contains($0)) }
            let next = bounded(pinned, pinned: [moved, anchor], explicit: explicit, hidden: Set(hidden))
            return next == stored ? nil : Patch(order: next, switchesToManual: false)
        }
        // The first move seeds the shown order only through the moved task and its anchor;
        // the rows below read as unplaced, and every placement already stored stays.
        let prefix = Array(sequence[...max(movedIndex, anchorIndex)])
        let seeded = Set(prefix)
        let seed = prefix + stored.filter { !seeded.contains($0) && (onPage.contains($0) || alive.contains($0)) }
        let planned = Self.sequence(visible, order: seed)
        let next =
            plan(sequence: planned, stored: seed, moving: moved, to: placement, keep: alive.contains, explicit: explicit)
            ?? bounded(seed, pinned: [moved, anchor], explicit: explicit, hidden: Set(hidden))
        return Patch(order: next, switchesToManual: true)
    }

    /// The stored list after moving `moved` next to an anchor (upstream `planViewOrder`).
    /// `sequence` is the page's IDs in the day order and must hold both. `nil` when
    /// nothing changes.
    static func plan(
        sequence: [String], stored: [String], moving moved: String, to placement: Placement,
        keep: (String) -> Bool, explicit: Set<String>
    ) -> [String]? {
        let anchor = placement.anchor
        guard anchor != moved, sequence.contains(moved), sequence.contains(anchor) else { return nil }
        let rest = sequence.filter { $0 != moved }
        guard let anchorIndex = rest.firstIndex(of: anchor) else { return nil }
        let target: Int
        switch placement {
        case .before: target = anchorIndex
        case .after: target = anchorIndex + 1
        }
        let next = Array(rest[..<target]) + [moved] + Array(rest[target...])
        guard next != sequence else { return nil }
        var placed = Set(stored)
        placed.insert(moved)
        guard let last = next.lastIndex(where: placed.contains) else { return nil }
        var out = Array(next[...last])
        // IDs not shown now: back after their stored predecessor, in stored order.
        let onPage = Set(sequence)
        var hidden = Set<String>()
        for (index, id) in stored.enumerated() {
            if onPage.contains(id) || hidden.contains(id) || !keep(id) { continue }
            var at = 0
            for earlier in stored[..<index].reversed() {
                // The moved task left its place: a hidden ID stays with the neighbours it had.
                if earlier == moved { continue }
                if let position = out.firstIndex(of: earlier) {
                    at = position + 1
                    break
                }
            }
            out.insert(id, at: at)
            hidden.insert(id)
        }
        let result = bounded(out, pinned: [moved, anchor], explicit: explicit, hidden: hidden)
        return result == stored ? nil : result
    }

    /// `list` cut to ``limit`` IDs, each pass from the end (upstream `boundOrder`): first
    /// the IDs no one placed by hand, then the placed IDs the page does not show, then
    /// the other placed ones. `pinned` (the moved task and its anchor) never leave.
    static func bounded(_ list: [String], pinned: [String], explicit: Set<String>, hidden: Set<String>) -> [String] {
        var out = list
        guard out.count > limit else { return out }
        let stays = Set(pinned)
        let passes: [(String) -> Bool] = [
            { !explicit.contains($0) && !hidden.contains($0) },
            { hidden.contains($0) },
            { _ in true },
        ]
        for evicts in passes {
            var index = out.count - 1
            while out.count > limit, index >= 0 {
                if !stays.contains(out[index]), evicts(out[index]) { out.remove(at: index) }
                index -= 1
            }
        }
        return out
    }

    /// Each placed ID's rank; an ID listed twice counts the first time.
    private static func rank(_ order: [String]) -> [String: Int] {
        var rank: [String: Int] = [:]
        for id in order where rank[id] == nil { rank[id] = rank.count }
        return rank
    }
}
