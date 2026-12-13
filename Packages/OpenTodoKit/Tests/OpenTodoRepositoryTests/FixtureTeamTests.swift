import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoRepository

/// Issue #159: the fixture repository answers team(), Assigned to me and the refused
/// writes as the live one does, so previews and snapshots show what the app does.
@Suite("FixtureRepository: teams")
struct FixtureTeamTests {
    private static let team = Team(
        me: "u-me",
        memberships: [
            ProjectMembership(projectID: "renovation", role: .editor, members: [ProjectMember(id: "u-alex", name: "Alex")]),
            ProjectMembership(projectID: "calendar", role: .viewer),
        ])

    private func make(team: Team = team) -> FixtureRepository {
        let now = Fixtures.referenceDate
        return FixtureRepository(
            projects: [
                Project(id: "renovation", name: "Renovation", position: 1),
                Project(id: "calendar", name: "Family calendar", position: 2),
            ],
            tasks: [
                TaskItem(id: "mine", title: "Order paint", projectID: "renovation", assigneeID: "u-me", createdAt: now),
                TaskItem(id: "theirs", title: "Measure", projectID: "renovation", assigneeID: "u-alex", createdAt: now),
                TaskItem(id: "viewed", title: "Dentist", projectID: "calendar", createdAt: now),
                TaskItem(id: "inbox", title: "Call", createdAt: now),
            ],
            calendar: Fixtures.referenceCalendar, now: { now }, team: team)
    }

    @Test("team() and Assigned to me follow setTeam and assignments")
    func teamAndAssigned() async throws {
        let repository = make(team: .none)
        #expect(await firstValue(from: repository.team()) == Team.none)
        #expect(await firstValue(from: repository.assignedToMe()) == [])

        await repository.setTeam(Self.team)
        #expect(await firstValue(from: repository.team()) { $0 == Self.team } == Self.team)
        #expect(await firstValue(from: repository.assignedToMe()) { !$0.isEmpty }?.map(\.id) == ["mine"])

        let inbox = try #require(await repository.taskSnapshot("inbox"))
        try await repository.perform(try #require(Command.assign(inbox, to: "u-me")))
        let assigned = await firstValue(from: repository.assignedToMe()) { $0.count == 2 }
        #expect(Set(assigned?.map(\.id) ?? []) == ["mine", "inbox"])
    }

    @Test("A viewer's writes are refused; a move into a shared project is a copy (issue #334)")
    func refusals() async throws {
        let repository = make()
        let viewed = try #require(await repository.taskSnapshot("viewed"))
        let inbox = try #require(await repository.taskSnapshot("inbox"))
        await #expect(throws: CommandError.unsupported("viewed", .readOnlyProject)) {
            try await repository.perform(.complete(viewed, at: Fixtures.referenceDate))
        }
        await #expect(throws: CommandError.unsupported("inbox", .readOnlyProject)) {
            try await repository.perform(
                .move(
                    id: .generate(), taskID: inbox.id, from: inbox.placement,
                    to: TaskPlacement(projectID: "calendar")))
        }
        #expect(await repository.taskSnapshot("viewed")?.isCompleted == false)

        let move = Command.move(
            id: .generate(), taskID: inbox.id, from: inbox.placement, to: TaskPlacement(projectID: "renovation"))
        try await repository.perform(move)
        #expect(await repository.taskSnapshot("inbox") == nil, "the original is tombstoned")
        let copy = try #require(
            await firstValue(from: repository.project("renovation")) { $0.contains { $0.title == "Call" } }?
                .first { $0.title == "Call" })
        #expect(copy.id != inbox.id)
        #expect(copy.projectID == "renovation")
        #expect(copy.createdAt == inbox.createdAt)

        try await repository.undo(move.id)
        #expect(await repository.taskSnapshot("inbox")?.projectID == nil)
        #expect(await repository.taskSnapshot(copy.id) == nil, "Undo tombstones the copy")
    }
}
