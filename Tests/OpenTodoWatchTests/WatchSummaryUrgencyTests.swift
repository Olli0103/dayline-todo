import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoWatch

// Audit U5: at the accessibility text sizes a task's summary draws the lines that say how
// urgent it is above its title, so a 40 mm Watch shows them before any scrolling. Which lines
// those are, and the order they are drawn in. The drawing itself is in the Watch snapshot
// tests (`notSynced`, `notSaved`); VoiceOver keeps reading the title first.

@Suite("Watch task summary at the accessibility sizes")
@MainActor
struct WatchSummaryUrgencyTests {
    /// The lines of a summary, in the order VoiceOver reads them, and whether each is urgent.
    struct Lines: CustomTestStringConvertible, Sendable {
        var urgent: [Bool]
        var drawn: [Int]

        var testDescription: String { "\(urgent) → \(drawn)" }
    }

    @Test(
        "Urgent lines are drawn first; each group keeps the order VoiceOver reads",
        arguments: [
            // Title, due, "Not synced": the German reference case at 40 mm and AX3.
            Lines(urgent: [false, true, true], drawn: [1, 2, 0]),
            // Title, due, "P1", "Completed", "Saved on Watch" of an open task.
            Lines(urgent: [false, true, true, false, false], drawn: [1, 2, 0, 3, 4]),
            // Title, due, "Completed", "Not synced": only the failure leads.
            Lines(urgent: [false, false, false, true], drawn: [3, 0, 1, 2]),
            // Nothing urgent ("Inbox", "Saved on Watch"): as written.
            Lines(urgent: [false, false, false], drawn: [0, 1, 2]),
            Lines(urgent: [], drawn: []),
        ])
    func drawingOrder(_ lines: Lines) {
        #expect(WatchUrgentFirstLayout.drawingOrder(urgent: lines.urgent) == lines.drawn)
    }

    @Test(
        "The due line of an open task leads when it names a time",
        arguments: [
            (WatchDueSummary.overdue(days: 3), true),
            (.overdue(days: 1), true),
            (.todayAllDay, true),
            (.today(at: referenceNow), true),
            (.deadline(CalendarDay(year: 2026, month: 3, day: 11)), true),
            (.dictated(.allDay(year: 2026, month: 3, day: 12), dayStartMinutes: 0), true),
            // No time to say: these stay below the title.
            (.started, false),
            (.noDueDate, false),
        ])
    func dueLeads(_ due: WatchDueSummary, leads: Bool) {
        #expect(WatchSummaryUrgency.leadsWithDue(due, isCompleted: false) == leads)
        #expect(!WatchSummaryUrgency.leadsWithDue(due, isCompleted: true), "A completed task is not urgent")
    }

    @Test("P1 and P2 lead for an open task only")
    func priorityLeads() {
        #expect(WatchSummaryUrgency.leadsWithPriority(isCompleted: false))
        #expect(!WatchSummaryUrgency.leadsWithPriority(isCompleted: true))
    }

    @Test(
        "Only a change that did not sync leads; one on its way stays below the title",
        arguments: [
            (SyncState.failed(.offline), true),
            (.rejected(reason: "forbidden"), true),
            (.savedOnWatch, false),
            (.sentToPhone, false),
            (.notSynced, false),
            (.synced, false),
        ])
    func statusLeads(_ state: SyncState, leads: Bool) {
        #expect(WatchSummaryUrgency.leadsWithStatus(state) == leads)
    }

    @Test("A completion the server refused: the task is open again, its due line and Not synced lead")
    func refusedCompletion() throws {
        let store = WatchTodayStore.inMemory(
            snapshot: fixtureSnapshot(), calendar: referenceCalendar, now: { referenceNow })
        #expect(store.complete(plumberID))
        let change = try #require(store.queue.changes.last)
        #expect(store.receive(.ack(.rejected(change.id, reason: "forbidden"))))

        let row = try #require(store.content().row(for: plumberID))
        #expect(!row.isCompleted, "A refused completion never took effect")
        #expect(row.due == .todayAllDay)
        #expect(row.change == .rejected(reason: "forbidden"))
        #expect(WatchSummaryUrgency.leadsWithDue(row.due, isCompleted: row.isCompleted))
        #expect(WatchSummaryUrgency.leadsWithStatus(try #require(row.change)))
    }

    @Test("A completion that failed to sync: Not synced leads, the done task's due line does not")
    func failedCompletion() throws {
        let store = WatchTodayStore.inMemory(
            snapshot: fixtureSnapshot(), calendar: referenceCalendar, now: { referenceNow })
        #expect(store.complete(plumberID))
        let saved = try #require(store.content().row(for: plumberID)?.change)
        #expect(!WatchSummaryUrgency.leadsWithStatus(saved), "Saved on Watch is on its way")

        let change = try #require(store.queue.changes.last)
        #expect(store.receive(.ack(.failed(change.id, .offline))))

        let row = try #require(store.content().row(for: plumberID))
        #expect(row.isCompleted)
        #expect(!WatchSummaryUrgency.leadsWithDue(row.due, isCompleted: row.isCompleted))
        #expect(WatchSummaryUrgency.leadsWithStatus(try #require(row.change)))
    }
}
