import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Today's order by hand on ``LiveRepository`` (issue #390): a move writes the account's
/// day order (`user_prefs.today_manual_order` on the row `me`, with `today_sort_by` and
/// `today_sort_dir` on the first move) as the OpenTodo web app does (upstream
/// web/src/lib/viewOrderMove.ts v1.15.0), in one batch, offline too; it survives a sync
/// round trip, and undo writes the previous values back.
@Suite("LiveRepository: the day order")
struct LiveDayOrderTests {
    private static let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)

    /// "a", "b" and "c" due today, as the server has them.
    private func harness(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind)
        for (index, id) in ["a", "b", "c"].enumerated() {
            h.server.seed(
                TaskItem(
                    id: TaskID(id), title: id, due: .allDay(Self.today), createdAt: Fixtures.referenceDate,
                    position: Double(index + 1) * 1_000))
        }
        await h.repository.refresh()
        return h
    }

    private func order(_ ids: [String]) -> JSONValue { .array(ids.map { .string($0) }) }

    private func stored(_ h: Harness) async throws -> DayOrderSettings {
        try #require(await firstValue(from: h.repository.dayOrder()))
    }

    /// The outbox as `entity id field = value`, in order.
    private func outbox(_ h: Harness) async throws -> [String] {
        try await h.outbox().map { op in
            "\(op.entity.kind.rawValue) \(op.entity.id) \(op.field) = \(String(decoding: op.value, as: UTF8.self))"
        }
    }

    @Test("The first move writes the list and switches Today to the day order, in one batch", arguments: StoreKind.allCases)
    func firstMove(kind: StoreKind) async throws {
        let h = try await harness(kind)
        #expect(try await stored(h) == .none)
        let id = try await h.repository.perform(
            StructureCommand(.placeInDayOrder("c", .before("a"), shown: ["a", "b", "c"])))
        #expect(
            try await outbox(h) == [
                #"user_prefs me today_manual_order = ["c","a","b"]"#,
                #"user_prefs me today_sort_by = "position""#,
                #"user_prefs me today_sort_dir = "asc""#,
            ])
        #expect(try await h.outbox().allSatisfy { $0.commandID == id }, "One command: one undo step")
        #expect(
            try await stored(h) == DayOrderSettings(sortBy: "position", sortDirection: "asc", order: ["c", "a", "b"]),
            "The move shows before any sync")
        #expect(try await h.task("c")?.position == 3_000, "No task is written")

        await h.repository.flush()
        #expect(h.server.register("user_prefs", "me", "today_manual_order")?.value == order(["c", "a", "b"]))
        #expect(h.server.register("user_prefs", "me", "today_sort_by")?.value == .string("position"))
        #expect(h.server.register("user_prefs", "me", "today_sort_dir")?.value == .string("asc"))
        #expect(try await h.outbox().isEmpty, "Confirmed")
    }

    @Test("The order survives a sync round trip, and the next move writes only the list", arguments: StoreKind.allCases)
    func roundTrip(kind: StoreKind) async throws {
        let h = try await harness(kind)
        try await h.repository.perform(StructureCommand(.placeInDayOrder("c", .before("a"), shown: ["a", "b", "c"])))
        await h.repository.flush()
        await h.repository.refresh()
        let manual = DayOrderSettings(sortBy: "position", sortDirection: "asc", order: ["c", "a", "b"])
        #expect(try await stored(h) == manual, "The pull does not overwrite it")

        // Today now shows c, a, b: move b above a.
        try await h.repository.perform(StructureCommand(.placeInDayOrder("b", .before("a"), shown: ["c", "a", "b"])))
        #expect(try await outbox(h) == [#"user_prefs me today_manual_order = ["c","b","a"]"#])
        await h.repository.flush()
        await h.repository.refresh()
        #expect(try await stored(h).order == ["c", "b", "a"])
        #expect(h.server.register("user_prefs", "me", "today_manual_order")?.value == order(["c", "b", "a"]))
    }

    @Test("Undo writes the previous list and sort back, after a sync too", arguments: StoreKind.allCases)
    func undo(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.write("user_prefs", "me", "today_sort_by", .string("priority"), ts: 5)
        h.server.write("user_prefs", "me", "today_manual_order", order(["b"]), ts: 5)
        await h.repository.refresh()
        #expect(try await stored(h) == DayOrderSettings(sortBy: "priority", sortDirection: "", order: ["b"]))

        let id = try await h.repository.perform(
            StructureCommand(.placeInDayOrder("c", .before("a"), shown: ["a", "b", "c"])))
        await h.repository.flush()
        // Seeded through the moved task; "b" was placed before and stays in the list.
        #expect(h.server.register("user_prefs", "me", "today_manual_order")?.value == order(["c", "a", "b"]))

        try await h.repository.undo(id)
        #expect(try await stored(h) == DayOrderSettings(sortBy: "priority", sortDirection: "", order: ["b"]))
        await h.repository.flush()
        await h.repository.refresh()
        #expect(h.server.register("user_prefs", "me", "today_manual_order")?.value == order(["b"]))
        #expect(h.server.register("user_prefs", "me", "today_sort_by")?.value == .string("priority"))
        #expect(h.server.register("user_prefs", "me", "today_sort_dir")?.value == .string(""))
        #expect(try await stored(h) == DayOrderSettings(sortBy: "priority", sortDirection: "", order: ["b"]))
    }

    @Test("A move works offline and goes out once the server is back", arguments: StoreKind.allCases)
    func offline(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.network = .offline }
        try await h.repository.perform(StructureCommand(.placeInDayOrder("b", .before("a"), shown: ["a", "b", "c"])))
        await h.repository.flush()
        #expect(try await stored(h).order == ["b", "a"], "Still applied while offline")
        #expect(h.server.register("user_prefs", "me", "today_manual_order") == nil)

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(h.server.register("user_prefs", "me", "today_manual_order")?.value == order(["b", "a"]))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("An order made in the web app arrives with sync; a later one there wins", arguments: StoreKind.allCases)
    func remote(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.write("user_prefs", "me", "today_sort_by", .string("position"), ts: 5)
        h.server.write("user_prefs", "me", "today_manual_order", order(["b", "a"]), ts: 5)
        await h.repository.refresh()
        #expect(try await stored(h) == DayOrderSettings(sortBy: "position", sortDirection: "", order: ["b", "a"]))

        try await h.repository.perform(StructureCommand(.placeInDayOrder("c", .before("b"), shown: ["b", "a", "c"])))
        await h.repository.flush()
        #expect(h.server.register("user_prefs", "me", "today_manual_order")?.value == order(["c", "b", "a"]))

        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000
        h.server.write("user_prefs", "me", "today_manual_order", order(["a"]), ts: later)
        await h.repository.refresh()
        #expect(try await stored(h).order == ["a"], "Whole-list last writer wins")
        #expect(try await h.outbox().isEmpty, "Reading sends nothing")
    }

    @Test("IDs of completed and deleted tasks leave the list on the next move; open ones elsewhere stay",
          arguments: StoreKind.allCases)
    func prunes(kind: StoreKind) async throws {
        let h = try await harness(kind)
        var done = TaskItem(id: "done", title: "done", due: .allDay(Self.today), createdAt: Fixtures.referenceDate)
        done.completedAt = Fixtures.referenceDate
        h.server.seed(done)
        // "later" is open and due another day: Today does not show it.
        h.server.seed(
            TaskItem(
                id: "later", title: "later", due: .allDay(Self.today.adding(days: 3)), createdAt: Fixtures.referenceDate))
        h.server.write("user_prefs", "me", "today_sort_by", .string("position"), ts: 5)
        h.server.write("user_prefs", "me", "today_manual_order", order(["a", "done", "gone", "later"]), ts: 5)
        await h.repository.refresh()

        try await h.repository.perform(StructureCommand(.placeInDayOrder("c", .before("a"), shown: ["a", "b", "c"])))
        #expect(try await stored(h).order == ["c", "a", "later"])
    }

    @Test("A first move in Upcoming writes the shared list and Upcoming's own sort, and survives a sync round trip",
        arguments: StoreKind.allCases)
    func upcoming(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.write("user_prefs", "me", "today_sort_by", .string("title"), ts: 5)
        await h.repository.refresh()
        let id = try await h.repository.perform(
            StructureCommand(.placeInDayOrder("c", .before("a"), shown: ["a", "b", "c"], page: .upcoming)))
        #expect(
            try await outbox(h) == [
                #"user_prefs me today_manual_order = ["c","a","b"]"#,
                #"user_prefs me upcoming_sort_by = "position""#,
                #"user_prefs me upcoming_sort_dir = "asc""#,
            ])
        let moved = DayOrderSettings(
            sortBy: "title", order: ["c", "a", "b"], upcomingSortBy: "position", upcomingSortDirection: "asc")
        #expect(try await stored(h) == moved, "Today keeps its own sort")
        #expect(try await stored(h).page(.upcoming).isManual)

        await h.repository.flush()
        await h.repository.refresh()
        #expect(try await stored(h) == moved, "The pull does not overwrite it")
        #expect(h.server.register("user_prefs", "me", "upcoming_sort_by")?.value == .string("position"))
        #expect(h.server.register("user_prefs", "me", "upcoming_sort_dir")?.value == .string("asc"))
        #expect(h.server.register("user_prefs", "me", "today_sort_by")?.value == .string("title"))

        // In the day order the next move in Upcoming writes only the list.
        try await h.repository.perform(
            StructureCommand(.placeInDayOrder("b", .before("a"), shown: ["c", "a", "b"], page: .upcoming)))
        #expect(try await outbox(h) == [#"user_prefs me today_manual_order = ["c","b","a"]"#])
        await h.repository.flush()

        try await h.repository.undo(id)
        await h.repository.flush()
        await h.repository.refresh()
        #expect(h.server.register("user_prefs", "me", "upcoming_sort_by")?.value == .string(""))
        #expect(h.server.register("user_prefs", "me", "today_manual_order")?.value == order([]))
    }

    @Test("Upcoming's sort chosen in the web app is read", arguments: StoreKind.allCases)
    func upcomingSortFromServer(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.write("user_prefs", "me", "upcoming_sort_by", .string("priority"), ts: 5)
        h.server.write("user_prefs", "me", "upcoming_sort_dir", .string("desc"), ts: 5)
        h.server.write("user_prefs", "me", "today_manual_order", order(["b", "a"]), ts: 5)
        await h.repository.refresh()
        let upcoming = try await stored(h).page(.upcoming)
        #expect(upcoming.sort == .priority && upcoming.isDescending && upcoming.order == ["b", "a"])
        #expect(try await stored(h).sort == .due, "Today's own sort is not Upcoming's")
    }

    @Test("A move that changes nothing is refused and writes nothing", arguments: StoreKind.allCases)
    func nothingToMove(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.write("user_prefs", "me", "today_sort_by", .string("position"), ts: 5)
        await h.repository.refresh()
        await #expect(throws: StructureError.cannotMove) {
            try await h.repository.perform(StructureCommand(.placeInDayOrder("a", .before("b"), shown: ["a", "b", "c"])))
        }
        await #expect(throws: StructureError.cannotMove) {
            try await h.repository.perform(StructureCommand(.placeInDayOrder("x", .before("b"), shown: ["a", "b", "c"])))
        }
        #expect(try await h.outbox().isEmpty)
    }
}
