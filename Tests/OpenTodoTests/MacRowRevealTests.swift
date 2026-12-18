#if os(macOS)
import OpenTodoModel
import Testing
@testable import OpenTodo

/// A task opened from a notification is selected while its list still loads (audit F-14):
/// the list scrolls to its row once the row is there.
@Suite("Scrolling the selected row into view")
struct MacRowRevealTests {
    @Test("A shown row is scrolled to at once")
    func shownRow() {
        var reveal = MacRowReveal()
        #expect(reveal.request(shown: "a", selection: ["a"]) == "a")
        #expect(reveal.rowsChanged(["a", "b"], selection: ["a"]) == nil)
    }

    @Test("A row that isn't there yet is scrolled to when it comes")
    func rowArrivesLater() {
        var reveal = MacRowReveal()
        #expect(reveal.request(shown: nil, selection: ["late"]) == nil)
        #expect(reveal.rowsChanged(["a"], selection: ["late"]) == nil)
        #expect(reveal.rowsChanged(["a", "late"], selection: ["late"]) == "late")
        #expect(reveal.rowsChanged(["late", "a"], selection: ["late"]) == nil, "Once")
    }

    @Test("Another selection, or several tasks, stop the wait")
    func selectionChanges() {
        var reveal = MacRowReveal()
        _ = reveal.request(shown: nil, selection: ["late"])
        #expect(reveal.rowsChanged(["a"], selection: ["a"]) == nil)
        #expect(reveal.rowsChanged(["a", "late"], selection: ["late"]) == nil)
        #expect(reveal.request(shown: nil, selection: ["a", "b"]) == nil)
        #expect(reveal.rowsChanged(["a", "b"], selection: ["a", "b"]) == nil)
    }
}
#endif
