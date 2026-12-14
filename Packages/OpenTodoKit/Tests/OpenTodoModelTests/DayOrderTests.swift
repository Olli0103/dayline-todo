import Foundation
import Testing
@testable import OpenTodoModel

private let keepAll: @Sendable (String) -> Bool = { _ in true }

/// The day order Today and Upcoming share (issue #390): a port of upstream
/// web/src/lib/viewOrder.ts and of `orderPatch` in web/src/lib/viewOrderMove.ts (v1.15.0).
/// The cases are upstream's (web/src/lib/viewOrder.test.ts, viewOrderMove.day.test.ts), so
/// a move here stores the list the web app would store.
@Suite("Day order")
struct DayOrderTests {
    private func plan(
        _ sequence: [String], _ stored: [String], _ moved: String, _ placement: DayOrder.Placement,
        keep: (String) -> Bool = keepAll
    ) -> [String]? {
        DayOrder.plan(
            sequence: sequence, stored: stored, moving: moved, to: placement, keep: keep, explicit: Set(stored))
    }

    @Test("Placed tasks come in the stored order, then the rest as they are; a task is listed once")
    func sequence() {
        #expect(DayOrder.sequence(["a", "b", "c", "d"], order: ["c", "a"]) == ["c", "a", "b", "d"])
        #expect(DayOrder.sequence(["a", "b", "a"], order: []) == ["a", "b"])
        #expect(DayOrder.sequence(["a", "b"], order: ["b", "x", "b"]) == ["b", "a"])
    }

    @Test("The prefix up to the moved task is stored: tasks below stay unplaced")
    func storesPrefix() {
        #expect(plan(["a", "b", "c", "d"], [], "d", .before("a")) == ["d"])
        #expect(plan(["a", "b", "c", "d"], [], "a", .after("c")) == ["b", "c", "a"])
    }

    @Test("Placed tasks below the moved one stay placed")
    func keepsPlaced() {
        #expect(plan(["c", "a", "b", "d"], ["c", "a"], "a", .before("c")) == ["a", "c"])
        #expect(plan(["c", "a", "b", "d"], ["c", "a"], "d", .after("c")) == ["c", "d", "a"])
    }

    @Test("Nothing to write: the task is already there, or a task is unknown")
    func nothing() {
        #expect(plan(["a", "b"], [], "a", .before("b")) == nil)
        #expect(plan(["a", "b"], [], "a", .after("a")) == nil)
        #expect(plan(["a", "b"], [], "x", .after("a")) == nil)
        #expect(plan(["a", "b"], [], "a", .after("x")) == nil)
    }

    @Test("An open task the page does not show stays after its predecessor; a gone one leaves")
    func hidden() {
        let keep: (String) -> Bool = { $0 == "h" }
        #expect(plan(["a", "b", "c"], ["a", "h", "g", "b"], "c", .before("a"), keep: keep) == ["c", "a", "h", "b"])
        #expect(plan(["a", "b"], ["h", "a"], "b", .before("a"), keep: keep) == ["h", "b", "a"])
    }

    @Test("Never more than 500 IDs: hidden ones leave first, then the tail")
    func bound() throws {
        let sequence = (0..<(DayOrder.limit + 10)).map { "t\($0)" }
        let out = try #require(plan(sequence, Array(sequence[..<DayOrder.limit]), sequence[sequence.count - 1], .before("t0")))
        #expect(out.count == DayOrder.limit)
        #expect(out.first == sequence.last)
        #expect(!out.contains("t\(DayOrder.limit - 1)"))

        let stored = (0..<5).map { "hidden\($0)" } + sequence[..<(DayOrder.limit - 5)]
        let next = try #require(plan(sequence, stored, "t499", .before("t0")))
        #expect(next.count == DayOrder.limit)
        #expect(next.filter { $0.hasPrefix("hidden") } == ["hidden0", "hidden1", "hidden2", "hidden3"])
        #expect(Array(next[4..<6]) == ["t499", "t0"])
    }

    @Test("A step names the neighbour in the group, or nothing at the edge")
    func steps() {
        let group = ["a", "b", "c"]
        #expect(DayOrder.placement(of: "b", in: group, .up) == .before("a"))
        #expect(DayOrder.placement(of: "b", in: group, .down) == .after("c"))
        #expect(DayOrder.placement(of: "c", in: group, .top) == .before("a"))
        #expect(DayOrder.placement(of: "a", in: group, .bottom) == .after("c"))
        #expect(DayOrder.placement(of: "a", in: group, .up) == nil)
        #expect(DayOrder.placement(of: "c", in: group, .down) == nil)
        #expect(DayOrder.placement(of: "a", in: group, .top) == nil)
        #expect(DayOrder.placement(of: "x", in: group, .down) == nil)
    }

    @Test("A drop goes before the next row of the task's group, else after the last one before it")
    func drops() {
        let rows = ["a", "b", "c", "d"]
        // The list still holds the dragged row: index 0 is before "a".
        #expect(DayOrder.placement(of: "c", droppedAt: 0, in: rows, group: rows) == .before("a"))
        // Dropped after "d" (index 4).
        #expect(DayOrder.placement(of: "a", droppedAt: 4, in: rows, group: rows) == .after("d"))
        // Dragging down counts the dragged row once: between "b" and "c" is index 2.
        #expect(DayOrder.placement(of: "a", droppedAt: 2, in: rows, group: rows) == .before("c"))
        // Where it already is: nothing.
        #expect(DayOrder.placement(of: "b", droppedAt: 1, in: rows, group: rows) == nil)
        #expect(DayOrder.placement(of: "b", droppedAt: 2, in: rows, group: rows) == nil)
        #expect(DayOrder.placement(of: "d", droppedAt: 4, in: rows, group: rows) == nil)
        // The task's group is "a" and "b" only (another part of the day follows): a drop
        // among the others lands at the group's end.
        #expect(DayOrder.placement(of: "a", droppedAt: 4, in: rows, group: ["a", "b"]) == .after("b"))
        #expect(DayOrder.placement(of: "b", droppedAt: 4, in: rows, group: ["a", "b"]) == nil)
        #expect(DayOrder.placement(of: "a", droppedAt: 3, in: rows, group: ["a"]) == nil)
    }

    @Test("The first move under another order switches to the day order, seeded from what the page shows")
    func firstMove() throws {
        // Upstream: "a keyboard step under another order switches to Manual order first".
        let patch = try #require(
            DayOrder.patch(.none, shown: ["one", "two"], moving: "two", to: .before("one"), isOpen: keepAll))
        #expect(patch == DayOrder.Patch(order: ["two", "one"], switchesToManual: true))

        // Sorted by title on the web: the rows through the moved task are seeded, the rest stay unplaced.
        let titled = DayOrderSettings(sortBy: "title", sortDirection: "", order: [])
        let moved = try #require(
            DayOrder.patch(titled, shown: ["a", "b", "c", "d"], moving: "b", to: .before("a"), isOpen: keepAll))
        #expect(moved == DayOrder.Patch(order: ["b", "a"], switchesToManual: true))

        // The day order reversed is not the day order this client shows: a move switches to ascending.
        let reversed = DayOrderSettings(sortBy: "position", sortDirection: "desc", order: ["a"])
        #expect(!reversed.isManual)
        #expect(
            DayOrder.patch(reversed, shown: ["a", "b"], moving: "b", to: .before("a"), isOpen: keepAll)?
                .switchesToManual == true)
    }

    @Test("In the day order a move writes only the list; at its place it writes nothing")
    func manualMove() throws {
        let manual = DayOrderSettings(sortBy: "position", sortDirection: "asc", order: ["c", "a"])
        #expect(manual.isManual)
        #expect(DayOrderSettings(sortBy: "position").isManual, "An empty direction reads as ascending")
        // The page shows the tasks in the day order: c, a, then b and d unplaced.
        let shown = ["c", "a", "b", "d"]
        let patch = try #require(DayOrder.patch(manual, shown: shown, moving: "d", to: .after("c"), isOpen: keepAll))
        #expect(patch == DayOrder.Patch(order: ["c", "d", "a"], switchesToManual: false))
        #expect(DayOrder.patch(manual, shown: shown, moving: "a", to: .after("c"), isOpen: keepAll) == nil)
        #expect(DayOrder.patch(manual, shown: shown, moving: "x", to: .after("c"), isOpen: keepAll) == nil)
    }

    @Test("Completed and deleted IDs leave on the next move; open tasks another page shows stay")
    func prunes() throws {
        // Upstream: order [a, b, c, d]; b completed, c deleted, d moved to another day; Today shows a and e.
        let stored = DayOrderSettings(sortBy: "position", sortDirection: "", order: ["a", "b", "c", "d"])
        let patch = try #require(
            DayOrder.patch(stored, shown: ["a", "e"], moving: "e", to: .before("a"), isOpen: { $0 == "d" }))
        #expect(patch.order == ["e", "a", "d"])
    }

    @Test("A first move past the cap keeps the placements already stored, the moved task and its neighbour")
    func capOnFirstMove() throws {
        // Upstream: "at the 500 cap a first move in a 600-row Upcoming keeps Today's placements".
        let rows = (0..<600).map { String(format: "u%03d", $0) }
        let stored = DayOrderSettings(sortBy: "", sortDirection: "", order: ["t1", "t2"])
        let patch = try #require(
            DayOrder.patch(stored, shown: rows, moving: rows[550], to: .before(rows[549]), isOpen: keepAll))
        #expect(patch.order.count <= DayOrder.limit)
        #expect(patch.order.contains("t1") && patch.order.contains("t2"))
        let moved = try #require(patch.order.firstIndex(of: rows[550]))
        #expect(patch.order.firstIndex(of: rows[549]) == moved + 1)
        #expect(Set(patch.order).count == patch.order.count, "Each ID once: the server refuses repeats")
    }

    @Test("Upcoming reads its own sort fields and shares the list with Today")
    func pages() {
        #expect(DayOrderPage.today.sortByField == "today_sort_by" && DayOrderPage.today.sortDirectionField == "today_sort_dir")
        #expect(DayOrderPage.upcoming.sortByField == "upcoming_sort_by")
        #expect(DayOrderPage.upcoming.sortDirectionField == "upcoming_sort_dir")
        let stored = DayOrderSettings(
            sortBy: "title", sortDirection: "desc", order: ["a", "b"], upcomingSortBy: "position",
            upcomingSortDirection: "")
        #expect(stored.page(.today) == stored)
        #expect(!stored.isManual && stored.sort == .title && stored.isDescending)
        let upcoming = stored.page(.upcoming)
        #expect(upcoming.isManual && upcoming.order == ["a", "b"], "The same list under Upcoming's own sort")
        #expect(DayOrderSettings(sortBy: "position").page(.upcoming).sort == .due, "Today's choice is not Upcoming's")
    }

    @Test("A first move in Upcoming is seeded from what Upcoming shows and keeps Today's placements")
    func upcomingFirstMove() throws {
        // Upstream: "reorders within a day of Upcoming, switching only Upcoming to Manual order,
        // seeded from what it shows": Thursday lists gym then bank, Friday shop.
        let stored = DayOrderSettings(sortBy: "title", order: ["t1"]).page(.upcoming)
        let patch = try #require(
            DayOrder.patch(stored, shown: ["gym", "bank", "shop"], moving: "bank", to: .before("gym"), isOpen: keepAll))
        #expect(patch == DayOrder.Patch(order: ["bank", "gym", "t1"], switchesToManual: true))
    }

    @Test("A line in another day places the task there; where the sequence already agrees it is pinned")
    func pins() throws {
        // Upstream: "a line in another day writes the date and the place": call (Wednesday) after gym (Thursday).
        let manual = DayOrderSettings(sortBy: "position", order: ["gym", "shop"])
        let dropped = try #require(
            DayOrder.patch(
                manual, shown: ["call", "gym", "shop"], moving: "call", to: .after("gym"), pins: true, isOpen: keepAll))
        #expect(dropped == DayOrder.Patch(order: ["gym", "call", "shop"], switchesToManual: false))

        // Upstream: "pins a task dropped into another day even where the sequence already agrees".
        let empty = DayOrderSettings(sortBy: "position")
        #expect(DayOrder.patch(empty, shown: ["mon", "tue"], moving: "mon", to: .before("tue"), isOpen: keepAll) == nil)
        let pinned = try #require(
            DayOrder.patch(empty, shown: ["mon", "tue"], moving: "mon", to: .before("tue"), pins: true, isOpen: keepAll))
        #expect(pinned == DayOrder.Patch(order: ["mon"], switchesToManual: false))

        // The rows above it are stored with it, and the other placements stay; hidden closed IDs leave.
        let placed = DayOrderSettings(sortBy: "position", order: ["x", "gone", "today"])
        let through = try #require(
            DayOrder.patch(
                placed, shown: ["x", "mon", "tue"], moving: "mon", to: .before("tue"), pins: true,
                isOpen: { $0 == "today" }))
        #expect(through.order == ["x", "mon", "today"])
        // A task that already has its place there writes nothing.
        let already = DayOrderSettings(sortBy: "position", order: ["mon"])
        #expect(
            DayOrder.patch(already, shown: ["mon", "tue"], moving: "mon", to: .before("tue"), pins: true, isOpen: keepAll)
                == nil)
    }

    @Test("Arranging tasks keeps the due order of the unplaced ones")
    func arranged() {
        let t0 = Date(timeIntervalSince1970: 1_773_223_200)
        let tasks = ["a", "b", "c", "d"].map { TaskItem(id: TaskID($0), title: $0, createdAt: t0) }
        #expect(DayOrder.arranged(tasks, order: ["d", "x", "b"]).map(\.id) == ["d", "b", "a", "c"])
        #expect(DayOrder.arranged(tasks, order: []).map(\.id) == ["a", "b", "c", "d"])
    }

    @Test("The stored sort reads as Today offers it: unknown, empty and not-offered values are the due order")
    func sortSettings() {
        #expect(DayOrderSettings.none.sort == .due && !DayOrderSettings.none.isDescending)
        #expect(DayOrderSettings(sortBy: "position", sortDirection: "desc").sort == .manual)
        #expect(DayOrderSettings(sortBy: "position", sortDirection: "desc").isDescending)
        #expect(DayOrderSettings(sortBy: "priority", sortDirection: "up").sort == .priority)
        #expect(!DayOrderSettings(sortBy: "priority", sortDirection: "up").isDescending)
        for (stored, sort) in [("created", DaySort.created), ("deadline", .deadline), ("title", .title), ("due", .due)] {
            #expect(DayOrderSettings(sortBy: stored).sort == sort)
        }
        for stored in ["urgency", "field:abc", "manual", "Position"] {
            #expect(DayOrderSettings(sortBy: stored).sort == .due)
            #expect(!DayOrderSettings(sortBy: stored).isManual)
        }
    }
}
