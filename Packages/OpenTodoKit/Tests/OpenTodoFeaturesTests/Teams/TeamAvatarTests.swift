import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

private let picture = Fixtures.sampleAvatarJPEG
private let newPicture = Fixtures.sampleAvatarJPEG + Data([0, 0])

@MainActor
private func makeModel(_ repository: FixtureRepository) -> (TeamModel, Task<Void, Never>) {
    let model = TeamModel(repository: repository)
    return (model, Task { await model.run() })
}

@Suite("Profile pictures in the team model (issue #397)")
@MainActor
struct TeamAvatarModelTests {
    private let sample = Fixtures.teamSample(.english)

    private func repository(team: Team? = nil) -> FixtureRepository {
        FixtureRepository(
            projects: sample.data.projects, tasks: sample.data.tasks, calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate }, team: team ?? sample.team)
    }

    @Test("Without a picture the own avatar stays empty and the version reads 0: the initial shows")
    func noPicture() async {
        let (model, run) = makeModel(repository())
        defer { run.cancel() }
        #expect(await eventually { model.team.me == Fixtures.teamUser && model.ownAvatarVersion == 0 })
        #expect(model.ownAvatar == nil)
        #expect(!model.mayHaveAvatar(Fixtures.teamUser))
        #expect(!model.mayHaveAvatar(Fixtures.teamMemberAlex))
        #expect(await model.avatar(of: Fixtures.teamMemberAlex, version: model.avatarVersion(of: Fixtures.teamMemberAlex)) == nil)
    }

    @Test("The own picture shows once it is known, follows a new version, and goes when it is removed")
    func ownPicture() async {
        let repository = repository()
        await repository.setAvatar(picture, version: 1, of: Fixtures.teamUser)
        let (model, run) = makeModel(repository)
        defer { run.cancel() }
        #expect(await eventually { model.ownAvatar == picture })
        #expect(model.ownAvatarVersion == 1)
        #expect(model.avatarVersion(of: Fixtures.teamUser) == 1)
        #expect(model.mayHaveAvatar(Fixtures.teamUser))

        await repository.setAvatar(newPicture, version: 2, of: Fixtures.teamUser)
        #expect(await eventually { model.ownAvatar == newPicture && model.ownAvatarVersion == 2 })

        await repository.setAvatar(nil, of: Fixtures.teamUser)
        #expect(await eventually { model.ownAvatar == nil && model.ownAvatarVersion == 0 })
    }

    @Test("A teammate's picture is read at the version the memberships list")
    func teammate() async {
        var team = sample.team
        for index in team.memberships.indices {
            for member in team.memberships[index].members.indices
            where team.memberships[index].members[member].id == Fixtures.teamMemberAlex {
                team.memberships[index].members[member].avatarVersion = 3
            }
        }
        let repository = repository(team: team)
        await repository.setAvatar(picture, version: 3, of: Fixtures.teamMemberAlex)
        let (model, run) = makeModel(repository)
        defer { run.cancel() }
        #expect(await eventually { model.team.sharesProjects })
        #expect(model.avatarVersion(of: Fixtures.teamMemberAlex) == 3)
        #expect(model.mayHaveAvatar(Fixtures.teamMemberAlex))
        #expect(!model.mayHaveAvatar(Fixtures.teamMemberSam))
        #expect(await model.avatar(of: Fixtures.teamMemberAlex, version: 3) == picture)
        #expect(await model.avatar(of: Fixtures.teamMemberAlex, version: 4) == nil, "Another version is another picture")
        #expect(await model.avatar(of: Fixtures.teamMemberSam, version: 0) == nil)
    }

    @Test("While the account's ID is unknown there is no own picture")
    func unknownAccount() async {
        let repository = repository(team: Team(me: nil, memberships: sample.team.memberships))
        await repository.setAvatar(picture, of: Fixtures.teamUser)
        let (model, run) = makeModel(repository)
        defer { run.cancel() }
        #expect(await eventually { model.team.sharesProjects })
        #expect(model.ownAvatar == nil)
        #expect(model.ownAvatarVersion == nil)

        await repository.setTeam(sample.team)
        #expect(await eventually { model.ownAvatar == picture })
    }

    @Test("Pictures are the account's in every workspace")
    func scoped() async {
        let repository = repository()
        await repository.setAvatar(picture, version: 1, of: Fixtures.teamUser)
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
            calendar: Fixtures.referenceCalendar)
        let run = Task { await lists.run() }
        defer { run.cancel() }
        #expect(await eventually { lists.team.ownAvatar == picture })
    }

    @Test("A task row draws the assignee only for an assigned task in a shared project")
    func rowAvatar() async {
        let (model, run) = makeModel(repository())
        defer { run.cancel() }
        #expect(await eventually { model.team.sharesProjects })
        func task(_ key: String) -> TaskItem? {
            sample.data.tasks.first { $0.id == TaskID("fixture-en-\(key)") }
        }
        let mine = task("order-paint").flatMap(model.rowAvatar(of:))
        #expect(mine == .init(userID: Fixtures.teamUser, name: "Robin", isUser: true))
        let theirs = task("measure-hallway").flatMap(model.rowAvatar(of:))
        #expect(theirs == .init(userID: Fixtures.teamMemberAlex, name: "Alex", isUser: false))
        #expect(task("pick-tiles").flatMap(model.rowAvatar(of:)) == nil, "Unassigned: nothing")

        // Outside shared projects an assignee draws nothing.
        var personal = TaskItem(id: "personal", title: "Water the plants", createdAt: Fixtures.referenceDate)
        personal.assigneeID = Fixtures.teamUser
        #expect(model.rowAvatar(of: personal) == nil)

        // Someone who left the project: their ID, no name, so the person symbol shows.
        var left = task("measure-hallway")
        left?.assigneeID = "someone-who-left"
        #expect(left.flatMap(model.rowAvatar(of:)) == .init(userID: "someone-who-left", name: nil, isUser: false))
    }
}
