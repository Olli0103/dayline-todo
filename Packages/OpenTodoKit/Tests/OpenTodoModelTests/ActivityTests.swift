import Foundation
import Testing
@testable import OpenTodoModel

private let me = UserID("u-me")
private let alex = UserID("u-alex")

private func event(
    _ id: String, _ kind: ActivityKind, by actor: ActivityActor = .account(me), entity: String = "task",
    of entityID: String = "t1", at seconds: TimeInterval, project: ProjectID? = nil, minutes: Int? = nil,
    deletes: Bool = false
) -> ActivityEvent {
    ActivityEvent(
        id: id, kind: kind, actor: actor, entity: entity, entityID: entityID, taskID: "t1", projectID: project,
        date: Date(timeIntervalSince1970: seconds), minutes: minutes, deletesEntity: deletes)
}

@Suite("Activity: kinds, filters, days and sums")
struct ActivityTests {
    @Test("Every kind has the server's filter category; an unknown one is other")
    func categories() {
        #expect(ActivityKind.reopened.category == .completed)
        #expect(ActivityKind.commentDeleted.category == .commented)
        #expect(ActivityKind.unassigned.category == .assigned)
        #expect(ActivityKind.timeChanged.category == .time)
        #expect(ActivityKind.moved.category == .other)
        #expect(ActivityKind("from_a_newer_server").category == .other)
    }

    @Test("A public link, a guest and a rule are never the account they are recorded for")
    func specialActors() {
        #expect(ActivityActor(accountID: "u-me", device: "public:l1") == .publicLink)
        #expect(ActivityActor(accountID: "u-me", device: "page:p1") == .guest(nil))
        #expect(ActivityActor(accountID: "u-me", device: "rule:r1") == .automation)
        #expect(ActivityActor(accountID: "u-me", device: "web:1") == .account(me))
        #expect(ActivityActor(accountID: "", device: nil) == .unknown)
        #expect(ActivityActor(accountID: nil, device: "server:boot") == .unknown)
    }

    @Test("The range includes its first instant and not its end; project, Inbox, person and kind narrow it")
    func query() {
        let inbox = event("a", .completed, at: 100)
        let home = event("b", .edited, by: .account(alex), at: 199, project: "home")
        let end = event("c", .completed, at: 200)
        func kept(_ query: ActivityQuery) -> [String] { [inbox, home, end].filter(query.matches).map(\.id) }
        let from = Date(timeIntervalSince1970: 100)
        let until = Date(timeIntervalSince1970: 200)
        #expect(kept(ActivityQuery(from: from, until: until)) == ["a", "b"])
        #expect(kept(ActivityQuery(project: .inbox)) == ["a", "c"])
        #expect(kept(ActivityQuery(project: .project("home"))) == ["b"])
        #expect(kept(ActivityQuery(actor: alex)) == ["b"])
        #expect(kept(ActivityQuery(categories: [.other])) == ["b"])
        #expect(kept(ActivityQuery()) == ["a", "b", "c"])
    }

    @Test("Days follow the account's day start, newest day and newest change first")
    func days() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let day = CalendarDay(year: 2026, month: 3, day: 11)
        let midnight = try #require(day.start(in: calendar)).timeIntervalSince1970
        let events = [
            event("early", .edited, at: midnight + 3_600), event("noon", .edited, at: midnight + 12 * 3_600),
            event("night", .edited, at: midnight + 20 * 3_600),
        ]
        let days = ActivityDay.grouping(events, calendar: calendar, dayStart: DayStart(minutes: 240))
        #expect(days.map(\.day) == [day, day.adding(days: -1)])
        #expect(days.map { $0.events.map(\.id) } == [["night", "noon"], ["early"]])
    }

    @Test("Changes without a person count for nobody")
    func attribution() {
        let summary = ActivitySummary(
            [
                event("1", .created, of: "t1", at: 1),
                event("2", .created, by: .account(alex), of: "t2", at: 2),
                event("3", .completed, by: .publicLink, of: "t2", at: 3),
                event("4", .completed, by: .unknown, of: "t3", at: 4),
            ], me: me)
        #expect(summary.mine == ActivityCounts(created: 1, changes: 1))
        #expect(summary.others == ActivityCounts(created: 1, changes: 1))
        #expect(summary.unattributed == ActivityCounts(completed: 2, changes: 2))
        #expect(summary.total == ActivityCounts(completed: 2, created: 2, changes: 4))
    }

    @Test("While the account is unknown nobody's changes are called the user's or the team's")
    func unknownAccount() {
        let summary = ActivitySummary([event("1", .completed, at: 1)], me: nil)
        #expect(summary.mine == ActivityCounts() && summary.others == ActivityCounts())
        #expect(summary.unattributed.completed == 1)
    }

    @Test("A task completed twice counts once, one reopened afterwards not at all")
    func completions() {
        let summary = ActivitySummary(
            [
                event("1", .completed, of: "twice", at: 1), event("2", .reopened, of: "twice", at: 2),
                event("3", .completed, of: "twice", at: 3),
                event("4", .completed, of: "open", at: 4), event("5", .reopened, by: .account(alex), of: "open", at: 5),
            ], me: me)
        #expect(summary.mine.completed == 1)
        #expect(summary.others.completed == 0)
        #expect(summary.total.changes == 5)
    }

    @Test("Tracked time uses an entry's latest length; a deleted one and an edit of an older one add nothing")
    func trackedTime() {
        let summary = ActivitySummary(
            [
                event("1", .timeTracked, entity: "time_entry", of: "e1", at: 1, minutes: 60),
                event("2", .timeChanged, entity: "time_entry", of: "e1", at: 2, minutes: 45),
                event("3", .timeTracked, entity: "time_entry", of: "e2", at: 3, minutes: 30),
                event("4", .timeChanged, entity: "time_entry", of: "e2", at: 4, minutes: 30, deletes: true),
                event("5", .timeChanged, entity: "time_entry", of: "e3", at: 5, minutes: 90),
            ], me: me)
        #expect(summary.mine.minutes == 45)
    }

    @Test("A new project is a change, not an added task")
    func projects() {
        let summary = ActivitySummary([event("1", .created, entity: "project", of: "p1", at: 1)], me: me)
        #expect(summary.mine == ActivityCounts(changes: 1))
    }
}
