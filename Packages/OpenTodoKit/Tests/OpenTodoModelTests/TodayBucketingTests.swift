import Foundation
import Testing
@testable import OpenTodoModel

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

private func instant(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso)!
}

private func day(_ string: String) -> CalendarDay {
    CalendarDay(string)!
}

private func local(_ due: Due, _ calendar: Calendar) -> String {
    let value = due.local(in: calendar)
    return "\(value.date) \(value.time?.description ?? "-")"
}

private func task(_ id: String, due: Due?, completedAt: Date? = nil, deletedAt: Date? = nil,
                  position: Double = 0) -> TaskItem {
    TaskItem(
        id: TaskID(id),
        title: id,
        due: due,
        completedAt: completedAt,
        deletedAt: deletedAt,
        createdAt: instant("2026-01-01T00:00:00Z"),
        position: position
    )
}

@Suite("Today and Overdue bucketing")
struct TodayBucketingTests {
    let berlin = calendar("Europe/Berlin")
    /// 11 March 2026, 11:00 in Berlin.
    let now = instant("2026-03-11T10:00:00Z")

    @Test("All-day: yesterday is overdue, today is today, tomorrow is upcoming")
    func allDay() {
        #expect(TodayBucketing.bucket(for: .allDay(day("2026-03-10")), now: now, calendar: berlin) == .overdue)
        #expect(TodayBucketing.bucket(for: .allDay(day("2026-03-11")), now: now, calendar: berlin) == .today)
        #expect(TodayBucketing.bucket(for: .allDay(day("2026-03-12")), now: now, calendar: berlin) == .upcoming)
        #expect(TodayBucketing.bucket(for: .allDay(day("2025-12-31")), now: now, calendar: berlin) == .overdue)
    }

    @Test("Floating timed: the time of day is ignored")
    func floatingTimed() {
        #expect(TodayBucketing.bucket(for: .floating(day("2026-03-11"), hour: 7), now: now, calendar: berlin) == .today)
        #expect(TodayBucketing.bucket(for: .floating(day("2026-03-11"), hour: 23, minute: 59), now: now, calendar: berlin) == .today)
        #expect(TodayBucketing.bucket(for: .floating(day("2026-03-10"), hour: 23, minute: 59), now: now, calendar: berlin) == .overdue)
        #expect(TodayBucketing.bucket(for: .floating(day("2026-03-12"), hour: 0), now: now, calendar: berlin) == .upcoming)
    }

    @Test("Floating dates read the same in every zone")
    func floatingEverywhere() {
        let due = Due.floating(day("2026-03-11"), hour: 9)
        // 11 March 23:30 in Honolulu is already 12 March in UTC.
        #expect(TodayBucketing.bucket(for: due, now: instant("2026-03-12T09:30:00Z"), calendar: calendar("Pacific/Honolulu")) == .today)
        // 12 March 00:30 in Auckland is still 11 March in UTC.
        #expect(TodayBucketing.bucket(for: due, now: instant("2026-03-11T11:30:00Z"), calendar: calendar("Pacific/Auckland")) == .overdue)
        #expect(TodayBucketing.bucket(for: Due.allDay(day("2026-03-11")), now: instant("2026-03-12T09:30:00Z"), calendar: calendar("Pacific/Honolulu")) == .today)
    }

    @Test("Zoned dues are converted to the viewer's zone (server-contract.md example)")
    func zoned() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 23:00 Tokyo on 12 Oct is 16:00 Berlin and 10:00 New York on 12 Oct.
        let late = Due.zoned(day("2026-10-12"), hour: 23, timeZone: tokyo)
        // 01:00 Tokyo on 13 Oct is 18:00 Berlin on 12 Oct.
        let early = Due.zoned(day("2026-10-13"), hour: 1, timeZone: tokyo)
        let noonBerlin = instant("2026-10-12T10:00:00Z")
        #expect(local(late, berlin) == "2026-10-12 16:00")
        #expect(local(late, calendar("America/New_York")) == "2026-10-12 10:00")
        #expect(local(early, berlin) == "2026-10-12 18:00")
        #expect(local(Due.floating(day("2026-10-13"), hour: 1), berlin) == "2026-10-13 01:00")
        #expect(local(Due.allDay(day("2026-10-13")), berlin) == "2026-10-13 -")
        #expect(TodayBucketing.bucket(for: early, now: noonBerlin, calendar: berlin) == .today)
        #expect(TodayBucketing.bucket(for: early, now: noonBerlin, calendar: calendar("Asia/Tokyo")) == .upcoming)
    }

    @Test("Zoned dues follow the server's DST rules")
    func zonedDST() {
        let zone = TimeZone(identifier: "Europe/Berlin")!
        // 02:30 on 29 March 2026 does not exist; the first valid instant is 03:00 CEST.
        let gap = Due.zoned(day("2026-03-29"), hour: 2, minute: 30, timeZone: zone)
        #expect(gap.zonedInstant == instant("2026-03-29T01:00:00Z"))
        // 02:30 on 25 October 2026 happens twice; the first one is in CEST.
        let overlap = Due.zoned(day("2026-10-25"), hour: 2, minute: 30, timeZone: zone)
        #expect(overlap.zonedInstant == instant("2026-10-25T00:30:00Z"))
        let normal = Due.zoned(day("2026-03-11"), hour: 9, timeZone: zone)
        #expect(normal.zonedInstant == instant("2026-03-11T08:00:00Z"))
    }

    @Test("Buckets skip completed, deleted and undated tasks and sort all-day first")
    func buckets() {
        let tasks = [
            task("timed-late", due: .floating(day("2026-03-11"), hour: 18), position: 1),
            task("all-day", due: .allDay(day("2026-03-11")), position: 2),
            task("timed-early", due: .floating(day("2026-03-11"), hour: 8), position: 3),
            task("timed-early-b", due: .floating(day("2026-03-11"), hour: 8), position: 0),
            task("done", due: .allDay(day("2026-03-11")), completedAt: now),
            task("deleted", due: .allDay(day("2026-03-11")), deletedAt: now),
            task("undated", due: nil),
            task("old", due: .allDay(day("2026-03-01"))),
            task("yesterday", due: .floating(day("2026-03-10"), hour: 9)),
            task("next-week", due: .allDay(day("2026-03-18"))),
        ]
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: berlin)
        #expect(buckets.overdue.map(\.id.rawValue) == ["old", "yesterday"])
        #expect(buckets.today.map(\.id.rawValue) == ["all-day", "timed-early-b", "timed-early", "timed-late"])
        #expect(buckets.count == 6)
        #expect(TodayBucketing.bucket(for: tasks[4], now: now, calendar: berlin) == nil)
        #expect(TodayBucketing.bucket(for: tasks[5], now: now, calendar: berlin) == nil)
    }

    @Test("Days overdue counts calendar days")
    func daysOverdue() {
        #expect(TodayBucketing.daysOverdue(.allDay(day("2026-03-10")), now: now, calendar: berlin) == 1)
        #expect(TodayBucketing.daysOverdue(.allDay(day("2026-03-04")), now: now, calendar: berlin) == 7)
        #expect(TodayBucketing.daysOverdue(.allDay(day("2026-02-28")), now: now, calendar: berlin) == 11)
        #expect(TodayBucketing.daysOverdue(.allDay(day("2026-03-11")), now: now, calendar: berlin) == 0)
        #expect(TodayBucketing.daysOverdue(.floating(day("2026-03-10"), hour: 23), now: now, calendar: berlin) == 1)
    }
}

@Suite("Model values")
struct ModelValueTests {
    @Test("Identifiers encode as plain strings and accept any server ID")
    func identifierCoding() throws {
        let id: TaskID = "abc-123"
        let data = try JSONEncoder().encode([id])
        #expect(String(decoding: data, as: UTF8.self) == #"["abc-123"]"#)
        #expect(try JSONDecoder().decode([TaskID].self, from: data) == [id])
        let opaque = try JSONDecoder().decode([TaskID].self, from: Data(#"["me","series:2026-03-11","a.b@c+d=e~f"]"#.utf8))
        #expect(opaque.allSatisfy { $0.isWellFormed })
        #expect(TaskID.generate() != TaskID.generate())
        #expect(TaskID.generate().isWellFormed)
        #expect(!TaskID("").isWellFormed)
        #expect(!TaskID("has space").isWellFormed)
        #expect(!TaskID(String(repeating: "a", count: 65)).isWellFormed)
        #expect(TaskID(String(repeating: "a", count: 64)).isWellFormed)
    }

    @Test("Due uses the server's wire format")
    func dueWireFormat() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let zoned = Due.zoned(day("2026-03-11"), hour: 9, minute: 5, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        #expect(String(decoding: try encoder.encode(zoned), as: UTF8.self)
            == #"{"date":"2026-03-11","time":"09:05","tz":"Asia\/Tokyo"}"#)
        #expect(String(decoding: try encoder.encode(Due.allDay(day("2026-03-11"))), as: UTF8.self)
            == #"{"date":"2026-03-11"}"#)
        let decoded = try JSONDecoder().decode(Due.self, from: Data(#"{"date":"2026-12-31","time":"23:59"}"#.utf8))
        #expect(decoded == .floating(day("2026-12-31"), hour: 23, minute: 59))
        #expect(!decoded.isAllDay)
        #expect(!decoded.isZoned)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Due.self, from: Data(#"{"date":"2026-02-30"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Due.self, from: Data(#"{"date":"2026-02-01","time":"24:00"}"#.utf8))
        }
    }

    @Test("A zone is only kept together with a time")
    func zoneNeedsTime() {
        let due = Due(date: day("2026-03-11"), time: nil, timeZoneIdentifier: "Asia/Tokyo")
        #expect(due.timeZoneIdentifier == nil)
        #expect(due.isAllDay)
    }

    @Test("Tasks, projects and drafts survive a Codable round trip")
    func codable() throws {
        let task = TaskItem(
            id: "t", title: "Steuererklärung", notes: "Belege",
            due: .zoned(day("2026-01-02"), hour: 9, timeZone: TimeZone(identifier: "Europe/Berlin")!),
            priority: 1, labelIDs: ["l1", "l2"],
            completedAt: Date(timeIntervalSince1970: 2_000), deletedAt: Date(timeIntervalSince1970: 3_000),
            projectID: "p", sectionID: "s", parentID: "parent",
            createdAt: Date(timeIntervalSince1970: 500), position: 1.5,
            syncState: .rejected(reason: "forbidden")
        )
        let project = Project(id: "p", name: "Zuhause", position: 2, parentID: "root")
        let draft = TaskDraft(title: "  Milch kaufen ", due: .allDay(day("2026-01-02")), priority: 3)
        #expect(try JSONDecoder().decode(TaskItem.self, from: JSONEncoder().encode(task)) == task)
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project)) == project)
        #expect(try JSONDecoder().decode(TaskDraft.self, from: JSONEncoder().encode(draft)) == draft)
        #expect(draft.trimmedTitle == "Milch kaufen")
        #expect(draft.canSave)
        #expect(!TaskDraft(title: "  \n").canSave)
    }

    @Test("A task from a draft: trimmed title, default priority, position from creation time")
    func taskFromDraft() {
        let created = Date(timeIntervalSince1970: 100)
        let task = TaskItem(draft: TaskDraft(title: " Buy milk "), id: "t", createdAt: created)
        #expect(task.title == "Buy milk")
        #expect(task.isInInbox)
        #expect(!task.isCompleted)
        #expect(task.priority == 4)
        #expect(task.labelIDs.isEmpty)
        #expect(task.position == 100_000)
        #expect(task.syncState == .synced)
    }

    @Test("Inbox means no project and no due date")
    func inbox() {
        let created = Date(timeIntervalSince1970: 0)
        #expect(TaskItem(id: "a", title: "a", createdAt: created).isInInbox)
        #expect(!TaskItem(id: "b", title: "b", due: .allDay(day("2026-03-11")), createdAt: created).isInInbox)
        #expect(!TaskItem(id: "c", title: "c", projectID: "p", createdAt: created).isInInbox)
    }

    @Test("Lists sort by position, then ID")
    func listOrder() {
        let created = Date(timeIntervalSince1970: 0)
        let tasks = [
            TaskItem(id: "b", title: "", createdAt: created, position: 1),
            TaskItem(id: "c", title: "", createdAt: created, position: 0),
            TaskItem(id: "a", title: "", createdAt: created, position: 1),
        ]
        #expect(tasks.sortedForList().map(\.id.rawValue) == ["c", "a", "b"])
    }

    @Test("AppError helpers and Codable")
    func appError() throws {
        let all: [AppError] = [
            .offline, .tunnelUnavailable(cfRay: "ray1"), .timeout(), .accessGate, .accessExpired,
            .accessDenied(cfRay: "ray2"), .challenge(cfRay: nil), .unauthorized, .expired,
            .rateLimited(retryAfter: 120), .server(statusCode: 503),
            .contract(serverVersion: "1.2.0", minimumVersion: "1.4.0"),
        ]
        #expect(Set(all).count == 12)
        for error in all {
            #expect(try JSONDecoder().decode(AppError.self, from: JSONEncoder().encode(error)) == error)
        }
        #expect(AppError.tunnelUnavailable(cfRay: "ray1").cfRay == "ray1")
        #expect(AppError.offline.cfRay == nil)
        #expect(all.filter(\.requiresSignIn) == [.accessGate, .accessExpired, .unauthorized, .expired])
        #expect(all.filter(\.isTransient).count == 5)
    }

    @Test("Sync states: pending vs. settled")
    func syncState() {
        #expect(SyncState.notSynced.isPending)
        #expect(SyncState.savedOnWatch.isPending)
        #expect(SyncState.sentToPhone.isPending)
        #expect(!SyncState.synced.isPending)
        #expect(!SyncState.failed(.offline).isPending)
        #expect(!SyncState.rejected(reason: "forbidden").isPending)
    }

    @Test("Calendar dates respect month lengths and Gregorian century rules")
    func calendarDateParsing() {
        for text in ["1900-02-29", "2100-02-29", "2026-04-31", "2026-00-01", "2026-13-01",
                     "2026-01-00", "2026-01-32", "2026/01/01", "2026-0x-01", "2026-01-010"] {
            #expect(CalendarDay(text) == nil)
        }
        for text in ["2000-02-29", "2026-04-30", "2026-12-31", "9999-12-31"] {
            #expect(CalendarDay(text)?.description == text)
        }
        #expect(CalendarDay("2026-+1-+2") == CalendarDay(year: 2026, month: 1, day: 2))
    }

    @Test("Calendar days and wall times")
    func calendarDayAndTime() {
        #expect(day("2026-12-31").adding(days: 1) == day("2027-01-01"))
        #expect(day("2026-03-01").adding(days: -1) == day("2026-02-28"))
        #expect(day("2026-03-01").description == "2026-03-01")
        #expect(day("2026-03-01").days(until: day("2026-03-11")) == 10)
        #expect(CalendarDay("2026-3-1") == nil)
        #expect(CalendarDay("2026-02-29") == nil)
        #expect(CalendarDay("2028-02-29") != nil)
        #expect(WallTime("07:05") == WallTime(hour: 7, minute: 5))
        #expect(WallTime(hour: 7, minute: 5).description == "07:05")
        #expect(WallTime("7:05") == nil)
        #expect(WallTime("23:60") == nil)
    }
}
