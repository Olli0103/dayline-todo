import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

private func fixtureRepository(_ data: FixtureDataset) -> FixtureRepository {
    FixtureRepository(
        projects: data.projects, tasks: data.tasks, sections: data.sections, labels: data.labels,
        calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
}

extension Repository {
    /// Every completed task in `scope`, in one page.
    fileprivate func completedTasks(_ scope: CompletedScope) async -> [TaskID]? {
        await firstValue(from: completed(scope, limit: .max))?.tasks.map(\.id)
    }
}

/// The Completed list (issues #89, #168) in both repositories.
@Suite("Repository: completed")
struct CompletedRepositoryTests {
    typealias T = Fixtures.SampleTask
    typealias P = Fixtures.SampleProject
    let now = Fixtures.referenceDate

    @Test("FixtureRepository: every completed task newest first, and per project", arguments: FixtureLanguage.allCases)
    func fixtureSample(language: FixtureLanguage) async {
        let repository = fixtureRepository(Fixtures.sample(language))
        func ids(_ tasks: [T]) -> [TaskID] { tasks.map { $0.id(language) } }

        // The skipped record (.waterVegetables) is not a completion (issue #83).
        #expect(
            await repository.completedTasks(.all)
                == ids([.waterPlants, .bookFlights, .fixBikeLight, .weeklyReview, .cleanGutters]))
        #expect(await repository.completedTasks(.project(P.work.id(language))) == ids([.bookFlights, .weeklyReview]))
        #expect(
            await repository.completedTasks(.project(P.home.id(language)))
                == ids([.waterPlants, .cleanGutters]))
        #expect(await repository.completedTasks(.project(P.garden.id(language))) == [])
        #expect(await repository.completedTasks(.project("unknown")) == [])
    }

    @Test("FixtureRepository: a page holds the newest tasks and the count")
    func fixturePage() async {
        let repository = fixtureRepository(Fixtures.sample(.english))
        let page = await firstValue(from: repository.completed(.all, limit: 2))
        #expect(page?.tasks.map(\.id) == [T.waterPlants.id(.english), T.bookFlights.id(.english)])
        #expect(page?.totalCount == 5 && page?.hasMore == true, "The skipped record is not counted (issue #83)")
        #expect(await repository.completedSnapshot(.all, limit: 0) == CompletedPage(tasks: [], totalCount: 5))
        #expect(await repository.completedSnapshot(.all, limit: -1).tasks == [], "Below 0 counts as 0")
        #expect(await repository.completedSnapshot(.all, limit: 5).hasMore == false)
    }

    @Test("FixtureRepository: reopening drops a task out, undo brings it back in its place")
    func fixtureReopenAndUndo() async throws {
        let repository = fixtureRepository(Fixtures.sample(.english))
        let stream = repository.completed(.all, limit: .max)
        let bike = try #require(await repository.task(T.fixBikeLight.id(.english)))
        let before = await firstValue(from: stream)?.tasks.map(\.id)

        let reopen = try #require(Command.uncomplete(bike, id: "c1"))
        try await repository.perform(reopen)
        #expect(await firstValue(from: stream) { !$0.tasks.contains { $0.id == bike.id } } != nil)
        #expect(await repository.task(bike.id)?.completedAt == nil)

        try await repository.undo("c1")
        let after = await firstValue(from: stream) { $0.tasks.contains { $0.id == bike.id } }
        #expect(after?.tasks.map(\.id) == before, "The completion time is restored, so the order is too")
    }

    @Test("A skipped occurrence record is not listed or counted; reopened it is an open occurrence")
    func skippedOccurrence() async throws {
        let repository = fixtureRepository(Fixtures.sample(.english))
        let stream = repository.completed(.all, limit: .max)
        let home = repository.completed(.project(P.home.id(.english)), limit: .max)
        let skipped = try #require(await repository.task(T.waterVegetables.id(.english)))
        #expect(skipped.isCompleted && skipped.serverFacts.isSkipped)
        // Issue #83 (owner, 2026-12-10): hidden as upstream hides it (docs/recurrence.md).
        let before = try #require(await firstValue(from: stream))
        #expect(!before.tasks.contains { $0.id == skipped.id })
        #expect(before.totalCount == before.tasks.count)
        let homeBefore = try #require(await firstValue(from: home))
        #expect(!homeBefore.tasks.contains { $0.id == skipped.id })
        #expect(homeBefore.totalCount == 2, "Only the done tasks of Home count")
        #expect(await repository.completedTodaySnapshot().allSatisfy { !$0.serverFacts.isSkipped })

        // Issue #221: reopened (here or on another device), the record becomes an open
        // occurrence of its date; the series is not moved back. It keeps `skipped`.
        let reopen = try #require(Command.uncomplete(skipped, id: "c1"))
        try await repository.perform(reopen)
        let reopened = try #require(await repository.task(skipped.id))
        #expect(reopened.completedAt == nil && reopened.serverFacts.isSkipped)
        #expect(!reopened.isCompleted)
        #expect(await firstValue(from: stream) { !$0.tasks.contains { $0.id == skipped.id } } != nil)

        try await repository.undo("c1")
        #expect(await repository.task(skipped.id)?.completedAt == skipped.completedAt)
        let after = await firstValue(from: stream)
        #expect(after?.tasks.map(\.id) == before.tasks.map(\.id), "Skipped again: still not listed")
    }

    @Test("LiveRepository gives the same completed tasks as FixtureRepository", arguments: StoreKind.allCases)
    func liveParity(kind: StoreKind) async throws {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(
                kind, tasks: data.tasks, projects: data.projects, sections: data.sections, labels: data.labels)
            let fixture = fixtureRepository(data)

            let scopes = [CompletedScope.all, .project("unknown")] + data.projects.map { .project($0.id) }
            for scope in scopes {
                for limit in [1, 3, CompletedList.pageSize] {
                    let expected = await fixture.completedSnapshot(scope, limit: limit)
                    let live = await firstValue(from: h.repository.completed(scope, limit: limit))
                    #expect(live == expected, "\(language) \(scope) \(limit)")
                }
            }

            // After the same reopening, both still agree (sync states differ by design).
            let bike = T.bookFlights.id(language)
            let task = try #require(await fixture.task(bike))
            let command = try #require(Command.uncomplete(task, id: "c1"))
            try await h.repository.perform(command)
            try await fixture.perform(command)
            let live = await firstValue(from: h.repository.completed(.all, limit: .max)) {
                !$0.tasks.contains { $0.id == bike }
            }
            #expect(live?.tasks.map(\.id) == (await fixture.completedSnapshot(.all)).tasks.map(\.id))
            let work = CompletedScope.project(P.work.id(language))
            let liveWork = await firstValue(from: h.repository.completed(work, limit: .max)) {
                !$0.tasks.contains { $0.id == bike }
            }
            #expect(liveWork?.tasks.map(\.id) == (await fixture.completedSnapshot(work)).tasks.map(\.id))
        }
    }

    @Test("LiveRepository: a completion shows up at the top, a deleted task never", arguments: StoreKind.allCases)
    func liveUpdates(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let (first, _) = try await h.create("First")
        let (second, _) = try await h.create("Second")
        let stream = h.repository.completed(.all, limit: .max)
        #expect(await firstValue(from: stream)?.tasks == [])

        try await h.repository.perform(.complete(try #require(try await h.task(first)), at: h.clock.now))
        h.clock.advance(by: 60)
        try await h.repository.perform(.complete(try #require(try await h.task(second)), at: h.clock.now))
        #expect(await firstValue(from: stream) { $0.tasks.count == 2 }?.tasks.map(\.id) == [second, first])

        try await h.repository.perform(.delete(try #require(try await h.task(second))))
        #expect(await firstValue(from: stream) { $0.tasks.count == 1 }?.tasks.map(\.id) == [first])
    }

    @Test("LiveRepository: a page of the history; more with a higher limit", arguments: StoreKind.allCases)
    func livePaging(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        var completedOrder: [TaskID] = []
        for index in 0..<5 {
            let (id, _) = try await h.create("Task \(index)")
            try await h.repository.perform(.complete(try #require(try await h.task(id)), at: h.clock.now))
            h.clock.advance(by: 60)
            completedOrder.insert(id, at: 0)
        }
        let first = await firstValue(from: h.repository.completed(.all, limit: 2)) { $0.totalCount == 5 }
        #expect(first?.tasks.map(\.id) == Array(completedOrder.prefix(2)))
        #expect(first?.hasMore == true)
        let more = await firstValue(from: h.repository.completed(.all, limit: 4)) { $0.totalCount == 5 }
        #expect(more?.tasks.map(\.id) == Array(completedOrder.prefix(4)))
        let rest = await firstValue(from: h.repository.completed(.all, limit: 6)) { $0.totalCount == 5 }
        #expect(rest?.tasks.map(\.id) == completedOrder)
        #expect(rest?.hasMore == false)
    }
}
