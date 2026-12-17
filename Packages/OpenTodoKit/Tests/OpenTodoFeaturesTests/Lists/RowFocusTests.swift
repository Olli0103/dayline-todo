import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoModel

/// Where the focus goes back to (issue #411) and which commands reach the Mac's selection
/// (issue #422).
@Suite("Row focus")
@MainActor
struct RowFocusTests {
    // MARK: - History

    @Test("A row the list still shows gets the focus back itself")
    func sameRow() {
        var history = RowFocusHistory()
        history.rowsChanged(from: ["a", "b", "c"], to: ["a", "b", "c", "d"])
        #expect(history.target(for: "b", in: ["a", "b", "c", "d"]) == "b")
    }

    @Test("A row that left hands the focus to the row below it, the last row to the one above")
    func neighbour() {
        var history = RowFocusHistory()
        history.rowsChanged(from: ["a", "b", "c"], to: ["a", "c"])
        #expect(history.target(for: "b", in: ["a", "c"]) == "c")

        history.rowsChanged(from: ["a", "c"], to: ["a"])
        #expect(history.target(for: "c", in: ["a"]) == "a")
        #expect(history.target(for: "b", in: ["a"]) == "a", "b's stand-in left as well: its stand-in takes over")
    }

    @Test("Several rows that left together hand over to the nearest row that stayed")
    func severalLeft() {
        var history = RowFocusHistory()
        history.rowsChanged(from: ["a", "b", "c", "d", "e"], to: ["a", "e"])
        #expect(history.target(for: "b", in: ["a", "e"]) == "e")
        #expect(history.target(for: "d", in: ["a", "e"]) == "e")

        history.rowsChanged(from: ["a", "e"], to: ["a"])
        #expect(history.target(for: "c", in: ["a"]) == "a")
    }

    @Test("Nothing to focus for a task the list never showed, or when the list is empty")
    func noTarget() {
        var history = RowFocusHistory()
        #expect(history.target(for: "x", in: ["a", "b"]) == nil)
        history.rowsChanged(from: ["a"], to: [])
        #expect(history.target(for: "a", in: []) == nil)
        #expect(history.target(for: "a", in: ["z"]) == nil, "A new row is not the old one's neighbour")
    }

    @Test("A row that came back with Undo is itself again")
    func undo() {
        var history = RowFocusHistory()
        history.rowsChanged(from: ["a", "b", "c"], to: ["a", "c"])
        history.rowsChanged(from: ["a", "c"], to: ["a", "b", "c"])
        #expect(history.target(for: "b", in: ["a", "b", "c"]) == "b")
        history.rowsChanged(from: ["a", "b", "c"], to: ["a", "b"])
        #expect(history.target(for: "c", in: ["a", "b"]) == "b")
    }

    @Test("Rows that only change places hand nothing over")
    func reorder() {
        var history = RowFocusHistory()
        history.rowsChanged(from: ["a", "b", "c"], to: ["c", "a", "b"])
        #expect(history == RowFocusHistory())
    }

    // MARK: - Requests

    @Test("The list on screen answers a request once, and again when the row leaves")
    func requestFollowsTheRow() {
        let model = RowFocusModel()
        var history = RowFocusHistory()
        #expect(model.row(history: history, rows: ["a", "b"]) == nil, "No request yet")

        model.restore("a")
        #expect(model.request?.taskID == "a")
        #expect(model.row(history: history, rows: ["a", "b"]) == "a")
        #expect(model.row(history: history, rows: ["a", "b"]) == nil, "Already focused")

        // The completed task leaves a moment later: the next row takes over.
        history.rowsChanged(from: ["a", "b"], to: ["b"])
        #expect(model.row(history: history, rows: ["b"]) == "b")
        #expect(model.row(history: history, rows: ["b"]) == nil)
    }

    @Test("A list without the task leaves the request to the list that has it")
    func otherList() {
        let model = RowFocusModel()
        model.restore("a")
        #expect(model.row(history: RowFocusHistory(), rows: ["x", "y"]) == nil)
        #expect(model.row(history: RowFocusHistory(), rows: ["a"]) == "a")
    }

    @Test("A new request for the same task is a new value and is answered again")
    func repeatedRequest() {
        let model = RowFocusModel()
        model.restore("a")
        let first = model.request
        #expect(model.row(history: RowFocusHistory(), rows: ["a"]) == "a")
        model.restore("a")
        #expect(model.request != first)
        #expect(model.row(history: RowFocusHistory(), rows: ["a"]) == "a")
    }

    @Test("A request is not answered after its moment, or once it was cancelled")
    func expiry() {
        let clock = TestClock()
        let model = RowFocusModel(lifetime: 3, now: { clock.now })
        model.restore("a")
        clock.now += 2.5
        #expect(model.row(history: RowFocusHistory(), rows: ["a"]) == "a")

        model.restore("b")
        clock.now += 3.5
        #expect(model.row(history: RowFocusHistory(), rows: ["a", "b"]) == nil)
        #expect(model.request == nil)

        model.restore("b")
        model.cancel()
        #expect(model.row(history: RowFocusHistory(), rows: ["a", "b"]) == nil)
    }

    // MARK: - Navigation

    @Test("Closing a task's detail is told apart from every other navigation change")
    func closedTask() {
        var open = NavigationState(selection: .projects)
        open.setPath([.project("p1"), .task("t1")], for: .projects)
        var closed = open
        closed.setPath([.project("p1")], for: .projects)

        #expect(closed.closedTask(since: open) == "t1")
        #expect(open.openTask == "t1")
        #expect(closed.openTask == nil)
        #expect(open.closedTask(since: closed) == nil, "Opening is not closing")
        #expect(open.closedTask(since: open) == nil)

        var otherTab = open
        otherTab.selection = .today
        #expect(otherTab.closedTask(since: open) == nil, "Another tab: the detail is still open in its own")

        var root = open
        root.setPath([], for: .projects)
        #expect(root.closedTask(since: open) == nil, "The project went too: no list is left to return to")

        var anchors = closed
        anchors.setScrollAnchor("t9", for: .project("p1"))
        #expect(anchors.closedTask(since: open) == "t1", "A remembered scroll position doesn't matter")

        var inbox = NavigationState(selection: .inbox)
        inbox.setPath([.task("t2")], for: .inbox)
        #expect(NavigationState(selection: .inbox).closedTask(since: inbox) == "t2")
    }

    // MARK: - Mac

    @Test("Delete reaches the selection unless a text field has the insertion point or a sheet is in front")
    func deleteRoute() {
        #expect(SelectionCommandRoute.delete(isEditingText: false, isCovered: false) == .selection)
        #expect(SelectionCommandRoute.delete(isEditingText: true, isCovered: false) == .textField)
        #expect(SelectionCommandRoute.delete(isEditingText: true, isCovered: true) == .textField)
        #expect(SelectionCommandRoute.delete(isEditingText: false, isCovered: true) == .none)
    }

    @Test("Complete, Priority, When… and Move to Project… never reach a list behind a sheet")
    func commandRoute() {
        #expect(SelectionCommandRoute.command(isCovered: false) == .selection)
        #expect(SelectionCommandRoute.command(isCovered: true) == .none)
    }

    @Test("A moved task leaves the Inbox and its project, and stays in the other lists")
    func movedTaskLeaves() {
        #expect(SidebarItem.inbox.losesTask(movedTo: "p1"))
        #expect(!SidebarItem.inbox.losesTask(movedTo: nil))
        #expect(SidebarItem.project("p1").losesTask(movedTo: "p2"))
        #expect(SidebarItem.project("p1").losesTask(movedTo: nil))
        #expect(!SidebarItem.project("p1").losesTask(movedTo: "p1"))
        for item in [SidebarItem.today, .upcoming, .assigned, .projects, .completed, .trash] {
            #expect(!item.losesTask(movedTo: "p1"))
        }
    }
}

/// A clock the test moves forward.
@MainActor
private final class TestClock {
    var now = Date(timeIntervalSinceReferenceDate: 0)
}
