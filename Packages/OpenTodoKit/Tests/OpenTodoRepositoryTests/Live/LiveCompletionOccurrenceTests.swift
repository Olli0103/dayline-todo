import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// A completion names the occurrence the screen showed (C-3): the live repository drops it,
/// and writes nothing, when the series no longer stands on that occurrence, or while
/// another completion of it is still being sent. Two windows at once or a caller with an
/// outdated task never complete the next occurrence.
@Suite("LiveRepository: a completion keeps to the occurrence the user saw", .timeLimit(.minutes(2)))
struct LiveCompletionOccurrenceTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let nextWeek = today.adding(days: 7)

    /// A harness whose store holds the weekly series "series", due today, as pulled from the
    /// server, and the task as a screen shows it.
    private func seriesShown(_ kind: StoreKind) async throws -> (Harness, TaskItem) {
        let h = try await Harness(kind)
        let series = TaskItem(
            id: "series", title: "Synthetic bins", due: .allDay(Self.today), createdAt: Fixtures.referenceDate)
        h.server.seedSeries(series, next: [Self.nextWeek, Self.nextWeek.adding(days: 7)])
        await h.repository.refresh()
        let shown = try #require(try await h.task("series"))
        #expect(shown.currentOccurrence == Self.today)
        return (h, shown)
    }

    private static func completions(_ h: Harness) -> [String] {
        h.server.requests.filter { $0.hasSuffix("/complete") }
    }

    /// How the occurrence a screen still shows went away.
    enum Gone: String, CaseIterable, CustomTestStringConvertible {
        /// Completed on this device, from another window or a queued tap.
        case completedHere
        /// Skipped on this device.
        case skippedHere
        /// Another device completed it: the series is a week later.
        case movedElsewhere
        /// Another device ended the series.
        case endedElsewhere

        var testDescription: String { rawValue }
    }

    @Test(
        "A completion of an occurrence the series no longer stands on writes nothing",
        arguments: StoreKind.allCases, Gone.allCases)
    func staleTaskWritesNothing(kind: StoreKind, gone: Gone) async throws {
        let (h, shown) = try await seriesShown(kind)
        switch gone {
        case .completedHere:
            try await h.repository.perform(.complete(shown, at: h.clock.now))
        case .skippedHere:
            try await h.repository.actOnOccurrence(try #require(OccurrenceAction.skip(shown, at: h.clock.now)))
        case .movedElsewhere:
            h.server.write("series", "due", .object(["date": .string("2026-03-18")]), ts: 1_773_223_260_000)
            await h.repository.refresh()
        case .endedElsewhere:
            h.server.write("series", "completed_at", .number(1_773_223_260_000), ts: 1_773_223_260_000)
            await h.repository.refresh()
        }
        let stored = try await h.task("series")
        let requests = h.server.requests
        let serverSeries = h.server.task("series")

        // The task as the screen showed it, still on today.
        let stale = Command.complete(shown, at: h.clock.now)
        await #expect(throws: CommandError.occurrenceMoved("series")) { try await h.repository.perform(stale) }

        #expect(h.server.requests == requests, "nothing sent: \(h.server.requests.dropFirst(requests.count))")
        #expect(h.server.task("series") == serverSeries)
        #expect(try await h.task("series") == stored, "the series as stored stays as it is")
        #expect(try await h.task(TaskID("occ-series-\(Self.nextWeek)")) == nil, "next week's occurrence stays open")
        #expect(try await h.outbox().isEmpty)
        // Nothing to undo either.
        await #expect(throws: CommandError.unknownCommand(stale.id)) { try await h.repository.undo(stale.id) }
    }

    @Test("Two completions of the same occurrence at once complete it once", arguments: StoreKind.allCases)
    func twoCompletionsAtOnce(kind: StoreKind) async throws {
        let (h, shown) = try await seriesShown(kind)
        let repository = h.repository
        // Two windows, or a row and the detail, with the same task on screen.
        let first = Command.complete(shown, at: h.clock.now, id: "window-1")
        let second = Command.complete(shown, at: h.clock.now, id: "window-2")

        async let a = Self.outcome(of: first, on: repository)
        async let b = Self.outcome(of: second, on: repository)
        let outcomes = await [a, b]

        let stored = outcomes.compactMap { try? $0.get() }
        #expect(stored.count == 1, "stored: \(stored)")
        let dropped = outcomes.compactMap { outcome -> (any Error)? in
            if case let .failure(error) = outcome { error } else { nil }
        }
        #expect(dropped.count == 1)
        #expect(dropped.allSatisfy { ($0 as? CommandError) == .occurrenceMoved("series") }, "\(dropped)")
        #expect(Self.completions(h) == ["POST /api/v1/tasks/series/occurrences/2026-03-11/complete"])
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(try await h.task(TaskID("occ-series-\(Self.today)"))?.isCompleted == true)
        #expect(try await h.task(TaskID("occ-series-\(Self.nextWeek)")) == nil, "next week's occurrence stays open")
        #expect(try await h.outbox().isEmpty)
    }

    @Test(
        "A completion stored before it named an occurrence completes the series as before",
        arguments: StoreKind.allCases)
    func oldPayloadCompletes(kind: StoreKind) async throws {
        let (h, _) = try await seriesShown(kind)
        // As the outbox or the undo log kept it before the field existed.
        let old = #"{"complete":{"completedAt":794916000,"id":"old-command","taskID":"series"}}"#
        let command = try JSONDecoder().decode(Command.self, from: Data(old.utf8))
        #expect(command.occurrence == nil)

        try await h.repository.perform(command)

        #expect(Self.completions(h) == ["POST /api/v1/tasks/series/occurrences/2026-03-11/complete"])
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
    }

    private typealias Outcome = Result<CommandID, any Error>

    private static func outcome(of command: Command, on repository: LiveRepository) async -> Outcome {
        do {
            return .success(try await repository.perform(command))
        } catch {
            return .failure(error)
        }
    }
}
