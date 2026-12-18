import Testing
import OpenTodoFeatures
import OpenTodoModel

@MainActor
@Suite("Open task: the next one after a keyboard command")
struct OpenTaskHandOverTests {
    private let rows: [TaskID] = ["a", "b", "c"]

    private func handOver() -> OpenTaskHandOver {
        let handOver = OpenTaskHandOver()
        handOver.listAppeared(with: rows)
        return handOver
    }

    @Test("The row below opens once the completed one has left")
    func next() {
        let handOver = handOver()
        #expect(handOver.expectRemoval(of: "b"))
        // The completed row stays for a moment: nothing yet.
        #expect(handOver.rowsChanged(to: ["a", "b", "c"]) == nil)
        #expect(handOver.rowsChanged(to: ["a", "c"]) == .some("c"))
        // Once only.
        #expect(handOver.rowsChanged(to: ["a"]) == nil)
    }

    @Test("The last row hands over to the one above, the only row closes the task")
    func lastRow() {
        let handOver = handOver()
        handOver.expectRemoval(of: "c")
        #expect(handOver.rowsChanged(to: ["a", "b"]) == .some("b"))
        handOver.listAppeared(with: ["a"])
        handOver.expectRemoval(of: "a")
        #expect(handOver.rowsChanged(to: []) == .some(nil))
    }

    @Test("Subtasks that leave with their parent are skipped")
    func subtree() {
        let handOver = OpenTaskHandOver()
        handOver.listAppeared(with: ["parent", "child", "other"])
        handOver.expectRemoval(of: "parent")
        #expect(handOver.rowsChanged(to: ["other"]) == .some("other"))
    }

    @Test("A row that leaves by itself, or after another task opened, hands nothing over")
    func unannounced() {
        let handOver = handOver()
        #expect(handOver.rowsChanged(to: ["a", "c"]) == nil)
        handOver.expectRemoval(of: "a")
        handOver.cancel()
        #expect(handOver.rowsChanged(to: ["c"]) == nil)
        handOver.expectRemoval(of: "c")
        handOver.listAppeared(with: ["x"])
        #expect(handOver.rowsChanged(to: []) == nil)
    }

    @Test("A row that stays after the command hands nothing over when it leaves later")
    func expires() {
        var now = ContinuousClock.now
        let handOver = OpenTaskHandOver(now: { now })
        handOver.listAppeared(with: rows)
        handOver.expectRemoval(of: "b")
        // Search and Completed keep a completed row.
        #expect(handOver.rowsChanged(to: ["a", "b", "c"]) == nil)
        now += OpenTaskHandOver.window
        // Much later it leaves for another reason, deleted on another device: the open task stays.
        #expect(handOver.rowsChanged(to: ["a", "c"]) == nil)
    }

    @Test("A row that leaves within the moment after the command still hands over")
    func withinTheMoment() {
        var now = ContinuousClock.now
        let handOver = OpenTaskHandOver(now: { now })
        handOver.listAppeared(with: rows)
        handOver.expectRemoval(of: "b")
        now += .seconds(1)
        #expect(handOver.rowsChanged(to: ["a", "c"]) == .some("c"))
    }

    @Test("A task the list doesn't show can't leave it")
    func notInList() {
        #expect(!handOver().expectRemoval(of: "elsewhere"))
    }
}

@Suite("Window order")
struct WindowOrderTests {
    @Test("The window used last is in front, and the one before it takes over when it leaves")
    func order() {
        var windows = WindowOrder<Int>()
        #expect(windows.front == nil)
        windows.activated(1)
        windows.activated(2)
        #expect(windows.front == 2)
        windows.activated(1)
        #expect(windows.front == 1)
        windows.left(1)
        #expect(windows.front == 2)
        windows.left(2)
        #expect(windows.front == nil)
    }

    @Test("Only one window at a time takes a request")
    func oneWindow() {
        var windows = WindowOrder<Int>()
        for window in [1, 2, 3] { windows.activated(window) }
        #expect([1, 2, 3].filter { windows.front == $0 } == [3])
    }
}
