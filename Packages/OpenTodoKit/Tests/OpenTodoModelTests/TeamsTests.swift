import Foundation
import Testing

@testable import OpenTodoModel

private let t0 = Date(timeIntervalSince1970: 1_773_223_200)

private let me: UserID = "u-me"
private let alex = ProjectMember(id: "u-alex", name: "Alex", role: .owner)
private let sam = ProjectMember(id: "u-sam", name: "Sam", role: .editor)

/// A shared project the user edits, one they may only view, and one where they are the
/// only member.
private let team = Team(
    me: me,
    memberships: [
        ProjectMembership(
            projectID: "renovation", role: .editor, ownerID: alex.id,
            members: [sam, ProjectMember(id: me, name: "Robin", role: .editor), alex, sam]),
        ProjectMembership(projectID: "calendar", role: .viewer, ownerID: alex.id, members: [alex]),
        ProjectMembership(projectID: "solo", role: .owner, ownerID: me, members: [ProjectMember(id: me, name: "Robin")]),
    ])

private func task(_ id: String, project: ProjectID? = nil, assignee: UserID? = nil) -> TaskItem {
    TaskItem(id: TaskID(id), title: id, projectID: project, assigneeID: assignee, createdAt: t0)
}

@Suite("Teams: roles, assignees and others' tasks (issue #159)")
struct TeamsTests {
    @Test("Shared and read-only follow the memberships; a viewer and a missing role are read-only")
    func roles() {
        #expect(team.isShared("renovation"))
        #expect(team.isShared("calendar"))
        #expect(!team.isShared("garden"))
        #expect(!team.isShared(nil))
        #expect(team.isReadOnly("calendar"))
        #expect(!team.isReadOnly("renovation"))
        #expect(!team.isReadOnly("garden"))
        #expect(team.isReadOnly(task("t", project: "calendar")))
        #expect(!team.isReadOnly(task("t")))
        #expect(ProjectMembership(projectID: "x", role: ProjectRole("auditor")).isReadOnly == false)
        // Without a role: read-only for tasks, as for structure changes (issue #334).
        let unknown = ProjectMembership(projectID: "x", role: nil)
        #expect(unknown.isReadOnly)
        #expect(!ProjectRights("x", in: Team(me: me, memberships: [unknown])).canEditTasks)
        #expect(!Team(me: me, memberships: [unknown]).canWriteTasks(in: "x"))
        #expect(team.sharesProjects)
        #expect(!Team.none.sharesProjects)
        #expect(team.hasOtherMembers)
        #expect(!Team(me: me, memberships: [team.memberships[2]]).hasOtherMembers)
        #expect(!Team(me: nil, memberships: team.memberships).hasOtherMembers)
    }

    @Test("Assigned to someone else and to me, as upstream's day lists read it")
    func assignedTo() {
        #expect(team.isAssignedToSomeoneElse(task("t", assignee: "u-alex")))
        #expect(!team.isAssignedToSomeoneElse(task("t", assignee: me)))
        #expect(!team.isAssignedToSomeoneElse(task("t")))
        #expect(team.isAssignedToMe(task("t", assignee: me)))
        #expect(!team.isAssignedToMe(task("t")))
        let unknown = Team(me: nil, memberships: team.memberships)
        #expect(!unknown.isAssignedToSomeoneElse(task("t", assignee: "u-alex")))
        #expect(!unknown.isAssignedToMe(task("t", assignee: me)))
    }

    @Test("The assignee is named from the task's project members")
    func assignee() {
        #expect(team.assignee(of: task("t", project: "renovation")) == .nobody)
        #expect(team.assignee(of: task("t", project: "renovation", assignee: me)) == .you)
        #expect(team.assignee(of: task("t", project: "renovation", assignee: "u-sam")) == .member(sam))
        #expect(team.assignee(of: task("t", project: "renovation", assignee: "u-gone")) == .someoneElse("u-gone"))
        #expect(team.assignee(of: task("t", project: "garden", assignee: "u-sam")) == .someoneElse("u-sam"))
    }

    @Test("A shared project offers its members, the user first and each once; elsewhere only You")
    func assignment() {
        let shared = team.assignment(of: task("t", project: "renovation", assignee: "u-sam"))
        #expect(shared.members.map(\.id) == [me, "u-alex", "u-sam"])
        #expect(shared.canAssignOthers)
        #expect(shared.isEditable)
        #expect(shared.assignee == .member(sam))

        let viewing = team.assignment(of: task("t", project: "calendar"))
        #expect(!viewing.isEditable)

        let solo = team.assignment(of: task("t", project: "solo"))
        #expect(!solo.canAssignOthers)
        #expect(solo.members.map(\.id) == [me])

        let personal = team.assignment(of: task("t", project: "garden", assignee: me))
        #expect(!personal.canAssignOthers)
        #expect(personal.members.map(\.id) == [me])
        #expect(personal.assignee == .you)
        #expect(Team.none.assignment(of: task("t")).members.isEmpty)
    }

    @Test("Others' tasks leave Today, Upcoming and lists; nothing leaves while me is unknown")
    func withoutOthersTasks() {
        let mine = task("mine", project: "renovation", assignee: me)
        let theirs = task("theirs", project: "renovation", assignee: "u-alex")
        let open = task("open", project: "renovation")
        let buckets = TodayBuckets(overdue: [theirs], today: [mine, theirs, open], evening: [theirs])
        #expect(team.withoutOthersTasks(buckets) == TodayBuckets(today: [mine, open]))
        #expect(Team(me: nil, memberships: team.memberships).withoutOthersTasks(buckets) == buckets)

        let day1 = CalendarDay(year: 2026, month: 3, day: 12)
        let day2 = CalendarDay(year: 2026, month: 3, day: 13)
        let days = [UpcomingDay(day: day1, tasks: [theirs]), UpcomingDay(day: day2, tasks: [theirs, open])]
        #expect(team.withoutOthersTasks(days) == [UpcomingDay(day: day2, tasks: [open])])
        #expect(team.withoutOthersTasks([theirs, mine]) == [mine])
    }

    @Test("Writes in a viewed project are refused; moves into or out of a shared project are copies")
    func refusals() {
        let personalTask = task("t", project: "garden")
        let sharedTask = task("s", project: "renovation")
        let viewedTask = task("v", project: "calendar")
        func move(_ task: TaskItem, to project: ProjectID?) -> Command {
            .move(id: "c", taskID: task.id, from: task.placement, to: TaskPlacement(projectID: project))
        }
        // Issue #334: a move across sharing scopes is not refused; the repository copies it.
        let crossing: [(TaskItem, ProjectID?)] = [(personalTask, "renovation"), (sharedTask, nil), (sharedTask, "solo")]
        for (task, project) in crossing {
            #expect(team.refusal(for: move(task, to: project), current: task) == nil)
            #expect(team.isMoveAcrossSharing(move(task, to: project), current: task))
        }
        #expect(!team.isMoveAcrossSharing(move(personalTask, to: nil), current: personalTask))
        #expect(!team.isMoveAcrossSharing(move(sharedTask, to: "renovation"), current: sharedTask))
        #expect(team.refusal(for: move(personalTask, to: "calendar"), current: personalTask) == .readOnlyProject)
        #expect(team.refusal(for: move(viewedTask, to: nil), current: viewedTask) == .readOnlyProject)
        #expect(team.canWriteTasks(in: nil) && team.canWriteTasks(in: "renovation") && team.canWriteTasks(in: "garden"))
        #expect(!team.canWriteTasks(in: "calendar"))
        #expect(team.refusal(for: move(personalTask, to: nil), current: personalTask) == nil)
        #expect(team.refusal(for: move(sharedTask, to: "renovation"), current: sharedTask) == nil)
        #expect(team.refusal(for: move(viewedTask, to: "calendar"), current: viewedTask) == .readOnlyProject)

        let rename = Command.update(id: "c", taskID: viewedTask.id, changes: TaskChanges(title: .init(old: "v", new: "w")))
        #expect(team.refusal(for: rename, current: viewedTask) == .readOnlyProject)
        #expect(team.refusal(for: .complete(id: "c", taskID: viewedTask.id, completedAt: t0), current: viewedTask) == .readOnlyProject)
        #expect(team.refusal(for: .create(id: "c", task: viewedTask), current: nil) == .readOnlyProject)
        #expect(team.refusal(for: .delete(id: "c", task: viewedTask), current: nil) == .readOnlyProject)
        #expect(team.refusal(for: .create(id: "c", task: sharedTask), current: nil) == nil)

        let reminder = Reminder(id: "r", taskID: viewedTask.id, kind: .arrive, radiusMeters: 150, createdAt: t0)
        #expect(team.refusal(for: .addReminder(id: "c", reminder: reminder), current: viewedTask) == nil)
        #expect(team.refusal(for: .deleteReminder(id: "c", reminder: reminder), current: viewedTask) == nil)

        // Viewers may comment (upstream openspec/specs/comments/spec.md v1.15.0).
        let comment = TaskComment(taskID: viewedTask.id, authorID: "u-me", body: "Looks good", createdAt: t0)
        #expect(team.refusal(for: .addComment(id: "c", comment: comment), current: viewedTask) == nil)
        #expect(team.refusal(for: .deleteComment(id: "c", comment: comment), current: viewedTask) == nil)
    }

    @Test("assign writes an assignee change, and none when it would not change anything")
    func assign() throws {
        let open = task("t", project: "renovation")
        let command = try #require(Command.assign(open, to: me, id: "c"))
        #expect(command == .update(id: "c", taskID: open.id, changes: TaskChanges(assignee: .init(old: nil, new: me))))
        let assigned = try command.apply(to: open, at: t0)
        #expect(assigned.assigneeID == me)
        #expect(Command.assign(assigned, to: me) == nil)
        #expect(try command.inverse.apply(to: assigned, at: t0).assigneeID == nil)
    }
}
