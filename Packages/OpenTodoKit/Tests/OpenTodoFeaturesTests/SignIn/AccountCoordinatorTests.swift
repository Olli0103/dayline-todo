import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

@MainActor
struct AccountCoordinatorTests {
    @Test func samplesKeepIdenticalIDsSeparate() async throws {
        let coordinator = try AccountCoordinator.samples()
        let servers = coordinator.servers
        try #require(servers.count == 2)
        try await waitUntil { servers.allSatisfy { $0.projects.count == 2 && $0.workspaces.count == 2 } }
        let a = servers[0]
        let b = servers[1]
        let ref = ProjectRef("shared", owner: a.id)
        try coordinator.select(b.id, workspace: "team")
        #expect(coordinator.resolve(ref) === a)
        #expect(b.workspace == "team")
        #expect(a.workspace == "default")
        #expect(throws: AccountCoordinator.Failure.missing) { try coordinator.select(a.id, workspace: "gone") }
        #expect(coordinator.selected == b.id)
        for server in servers {
            var today = server.repository.today().makeAsyncIterator()
            let buckets = try #require(await today.next())
            #expect(buckets.all.map(\.title) == [server === a ? "Alpha · Launch" : "Beta · Plan"])
            var inbox = server.repository.inbox().makeAsyncIterator()
            let entries = try #require(await inbox.next())
            #expect(entries.map(\.title) == (server === a ? ["Alpha · Inbox"] : []))
            var stream = server.repository.project("shared").makeAsyncIterator()
            let tasks = try #require(await stream.next())
            #expect(tasks.first?.id == "one")
            #expect(tasks.first?.title == (server === a ? "Alpha · Launch" : "Beta · Launch"))
        }
        try await coordinator.remove(a.id)
        #expect(coordinator.resolve(ref) == nil)
        #expect(coordinator.resolve(ProjectRef("shared", owner: b.id)) === b)
        await coordinator.close()
        #expect(coordinator.servers.isEmpty)
    }

    @Test func renewBackgroundAndRemovalAreIndependent() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        let first = TargetLog()
        let second = TargetLog()
        let coordinator = try AccountCoordinator(manager: manager, transport: fixture.transport) { stored, _, _ in
            let log = stored.account.server == liveServer ? first : second
            return OpenedRepository(repository: FixtureRepository(), sync: log.target)
        }
        let a = signInResult(access: nil)
        let b = signInResult(access: nil, server: try ServerAddress(parsing: "b.example.test"))
        try coordinator.connect(a)
        let owner = try #require(coordinator.selected)
        try coordinator.connect(b)
        let other = try #require(coordinator.selected)
        #expect(throws: AccountCoordinator.Failure.identity) { try coordinator.connect(a) }
        #expect(throws: AccountCoordinator.Failure.identity) { try coordinator.connect(b, renewing: owner) }
        #expect(throws: AccountCoordinator.Failure.capacity) {
            try coordinator.connect(signInResult(server: try ServerAddress(parsing: "c.example.test")))
        }
        await coordinator.refresh()
        #expect(first.refreshes == 0 && second.refreshes == 0)
        coordinator.setActive(true)
        await coordinator.refresh()
        #expect(first.refreshes == 1 && second.refreshes == 1)
        coordinator.setActive(false)
        try coordinator.connect(a, renewing: owner)
        #expect(coordinator.selected == other)
        await coordinator.refresh()
        #expect(first.refreshes == 1 && second.refreshes == 1)
        try await coordinator.remove(owner)
        #expect(first.cancels == 1 && second.cancels == 0)
        coordinator.setActive(true)
        await coordinator.refresh()
        #expect(first.refreshes == 1 && second.refreshes == 2)
        await coordinator.close()
        #expect(second.cancels == 1)
        #expect(manager.accounts.count == 1)
        #expect(throws: AccountCoordinator.Failure.busy) { try coordinator.connect(a) }
    }
}

extension AccountCoordinatorTests {
    @Test func oneFailedOpenCanRecoverWithoutReplacingItsNeighbour() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        let a = try manager.add(signInResult(access: nil)).account
        let b = try manager.add(signInResult(access: nil, server: try ServerAddress(parsing: "b.example.test"))).account
        var fail = true
        let coordinator = try AccountCoordinator(manager: manager, transport: fixture.transport) { stored, _, _ in
            if stored.id == a.id && fail { throw AccountCoordinator.Failure.storage }
            return OpenedRepository(repository: FixtureRepository())
        }
        let neighbour = try #require(coordinator.servers.first)
        #expect(neighbour.id == .account(b.id))
        let name = try #require(coordinator.unavailable.first)
        #expect(throws: AccountCoordinator.Failure.storage) { try coordinator.retry(name) }
        fail = false
        try coordinator.retry(name)
        #expect(coordinator.servers.count == 2)
        #expect(coordinator.servers.first === neighbour)
        #expect(coordinator.unavailable.isEmpty)
        #expect(throws: AccountCoordinator.Failure.missing) { try coordinator.retry(name) }
        await coordinator.close()
    }

    @Test func refusesUnconfirmedIdentityAndProtectsUnsentChanges() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        let repository = FixtureRepository()
        let coordinator = try AccountCoordinator(manager: manager, transport: fixture.transport) { _, _, _ in
            OpenedRepository(repository: repository)
        }
        #expect(throws: AccountCoordinator.Failure.identity) { try coordinator.connect(signInResult(userID: nil)) }
        #expect(manager.accounts.isEmpty)
        try coordinator.connect(signInResult(access: nil))
        let owner = try #require(coordinator.selected)
        await repository.setOffline(true)
        try await repository.create(TaskDraft(title: "Unsynced"), taskID: "pending", at: Date())
        await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await coordinator.remove(owner) }
        #expect(coordinator.servers.first?.id == owner)
        #expect(manager.accounts.count == 1)
        await coordinator.close()
    }
}

extension AccountCoordinatorTests {
    @Test func separateDatabasesRetainCollidingTasksAcrossRestart() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        func launch() throws -> AccountCoordinator {
            let manager = AccountManager(
                registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
                transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
            return try AccountCoordinator(manager: manager, transport: fixture.transport) { account, client, url in
                guard let url else { throw AccountCoordinator.Failure.storage }
                return try OpenedRepository.live(databaseAt: url, client: client, userID: account.account.userID)
            }
        }

        let first = try launch()
        try first.connect(signInResult(access: nil))
        try first.connect(signInResult(access: nil, server: try ServerAddress(parsing: "b.example.test")))
        try #require(first.servers.count == 2)
        for server in first.servers {
            try await server.repository.base.create(TaskDraft(title: server.name), taskID: "collision")
        }
        await first.close()
        let second = try launch()
        try #require(second.servers.count == 2)
        for server in second.servers {
            var stream = server.repository.base.task("collision").makeAsyncIterator()
            let task = try #require(await stream.next())
            #expect(task?.title == server.name)
            await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await second.remove(server.id) }
        }
        await second.close()
    }
}
