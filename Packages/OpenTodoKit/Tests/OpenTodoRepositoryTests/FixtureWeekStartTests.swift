import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// ``FixtureRepository/weekStart()`` (issue #121): the initializer's value, changed with
/// ``FixtureRepository/setWeekStart(_:)`` as if another device had.
@Suite("FixtureRepository: week start")
struct FixtureWeekStartTests {
    @Test("System by default; the stream follows every change")
    func weekStart() async {
        let repository = FixtureRepository()
        let stream = repository.weekStart()
        #expect(await firstValue(from: stream) == .system)

        await repository.setWeekStart(.sunday)
        #expect(await firstValue(from: stream) { $0 == .sunday } == .sunday)
        await repository.setWeekStart(.monday)
        #expect(await firstValue(from: stream) { $0 == .monday } == .monday)
        #expect(await repository.currentWeekStart() == .monday)
    }

    @Test("Other changes do not repeat the week start")
    func noRepeats() async {
        let repository = FixtureRepository()
        let (values, continuation) = AsyncStream.makeStream(of: WeekStart.self)
        let collect = Task {
            for await value in repository.weekStart() { continuation.yield(value) }
        }
        defer { collect.cancel() }
        var iterator = values.makeAsyncIterator()
        #expect(await iterator.next() == .system)
        // A write notifies every observer; the week start did not change.
        await repository.setOffline(true)
        await repository.setWeekStart(.sunday)
        #expect(await iterator.next() == .sunday, "No second .system in between")
    }

    @Test("The initializer sets the account's week start")
    func initialValue() async {
        let repository = FixtureRepository(weekStart: .saturday)
        #expect(await repository.currentWeekStart() == .saturday)
    }

    @Test("user_prefs.week_start values; unknown ones mean the system's")
    func wireValues() {
        #expect(WeekStart(wireValue: "mon") == .monday)
        #expect(WeekStart(wireValue: "sun") == .sunday)
        #expect(WeekStart(wireValue: "sat") == .saturday)
        #expect(WeekStart(wireValue: "system") == .system)
        #expect(WeekStart(wireValue: "fri") == .system)
        #expect(WeekStart(wireValue: "") == .system)
    }
}
