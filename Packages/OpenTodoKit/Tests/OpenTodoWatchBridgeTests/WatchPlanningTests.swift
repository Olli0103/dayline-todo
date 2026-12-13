import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

/// WP-27b: the Watch's Today snapshot with deadlines and This Evening.
@Suite("Watch snapshot: planning fields")
struct WatchPlanningTests {
    private func task(
        _ id: String, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, evening: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: "Task \(id)", due: due, deadline: deadline, start: start, evening: evening,
            createdAt: Times.now)
    }

    @Test("The snapshot lists Overdue, the day and This Evening, and carries deadlines")
    func snapshot() throws {
        let tasks = [
            task("evening", due: .allDay(Times.today), evening: true), task("deadline", deadline: Times.today),
            task("passed", deadline: Times.today.adding(days: -1)), task("started", start: .date(Times.today)),
        ]
        let buckets = TodayBucketing.buckets(for: tasks, now: Times.now, calendar: Times.calendar)
        let snapshot = TodaySnapshot(generatedAt: Times.now, buckets: buckets)
        #expect(snapshot.items.map(\.id) == ["passed", "deadline", "started", "evening"])
        #expect(snapshot.items.map(\.isOverdue) == [true, false, false, false])
        #expect(snapshot.items.first { $0.id == "deadline" }?.deadline == Times.today)
        #expect(snapshot.totalCount == 4)
        let decoded = try JSONDecoder().decode(TodaySnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded == snapshot)
    }

    @Test("An item from a peer without deadlines still decodes")
    func olderItem() throws {
        let json = #"{"id":"t","title":"T","isOverdue":false,"isCompleted":false}"#
        let item = try JSONDecoder().decode(TodaySnapshot.Item.self, from: Data(json.utf8))
        #expect(item.deadline == nil && item.due == nil)
    }

    @Test("After midnight a deadline of today becomes overdue, also for a task due later")
    func rebucketed() {
        let items = [
            TodaySnapshot.Item(id: "today", title: "T", due: nil, isOverdue: false, deadline: Times.today),
            TodaySnapshot.Item(
                id: "due-later", title: "T", due: .allDay(Times.today.adding(days: 3)), isOverdue: false,
                deadline: Times.today),
            TodaySnapshot.Item(
                id: "tomorrow", title: "T", due: .allDay(Times.today.adding(days: 1)), isOverdue: false),
            TodaySnapshot.Item(id: "started", title: "T", due: nil, isOverdue: false),
        ]
        let snapshot = TodaySnapshot(generatedAt: Times.now, items: items)
        // On the day itself the item due tomorrow is Upcoming and not shown.
        #expect(
            snapshot.rebucketed(now: Times.now, calendar: Times.calendar).items.map(\.id) == [
                "today", "due-later", "started",
            ])
        let nextMorning = snapshot.rebucketed(now: Times.at(20 * 3_600), calendar: Times.calendar)
        #expect(nextMorning.items.map(\.id) == ["today", "due-later", "tomorrow", "started"])
        #expect(nextMorning.items.map(\.isOverdue) == [true, true, false, false])

        // A deadline-only item whose deadline lies ahead in the viewer's zone leaves Today.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let ahead = TodaySnapshot(
            generatedAt: Times.now,
            items: [
                TodaySnapshot.Item(
                    id: "ahead", title: "T", due: nil, isOverdue: false, deadline: Times.today.adding(days: 2))
            ])
        #expect(ahead.rebucketed(now: Times.now, calendar: tokyo).items.isEmpty)
    }
}
