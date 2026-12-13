import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// WP-45 (issue #92): task locations, saved locations and location reminders through the
/// live repository: the ops each command writes, undo, the refusals, and parity with
/// ``FixtureRepository`` on both stores.
@Suite("LiveRepository: locations and location reminders")
struct LiveLocationTests {
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    private func task(_ id: TaskID, _ title: String = "Task", due: Due? = nil) -> TaskItem {
        TaskItem(id: id, title: title, due: due, createdAt: Fixtures.referenceDate)
    }

    /// A harness whose store holds what the server holds after one pull.
    private func pulled(
        _ kind: StoreKind, _ tasks: [TaskItem], extra: (FakeServer) -> Void = { _ in }
    ) async throws -> Harness {
        let h = try await Harness(kind)
        for task in tasks { h.server.seed(task) }
        extra(h.server)
        await h.repository.refresh()
        #expect(try await h.repository.statusSnapshot().lastError == nil)
        return h
    }

    /// The ops `command` enqueued, as `entity.field=value`.
    private func ops(of command: Command, in h: Harness) async throws -> [String] {
        try await h.store.pendingOps(.command(command.id), limit: nil).map { op in
            "\(op.entity).\(op.field)=" + String(decoding: op.value, as: UTF8.self)
        }
    }

    /// `perform` throws `unsupported(taskID, reason)` and nothing reaches the outbox.
    private func expectRefused(
        _ command: Command, _ reason: UnsupportedWrite, in h: Harness,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let before = try await h.outbox().count
        await #expect(throws: CommandError.unsupported(command.taskID, reason), sourceLocation: sourceLocation) {
            try await h.repository.perform(command)
        }
        #expect(try await h.outbox().count == before, "no op is produced", sourceLocation: sourceLocation)
    }

    private func reminder(_ id: ReminderID, in h: Harness) async throws -> Reminder? {
        try await h.store.write { try $0.reminder(id) }
    }

    // MARK: - Task location

    @Test("Setting a location writes one whole location value; undo writes the old one", arguments: StoreKind.allCases)
    func setLocation(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t")]) { server in
            server.write("place", "gym", "name", .string("Gym"), ts: 1)
            server.write("place", "gym", "geo", .object(["lat": .number(0.0303), "lon": .number(0.0404)]), ts: 1)
        }
        let stored = try #require(try await h.task("t"))
        let typed = try #require(TaskLocation.typed(name: "  Garage "))
        let set = try #require(Command.setLocation(stored, to: typed, id: "c1"))
        try await h.repository.perform(set)
        #expect(try await ops(of: set, in: h) == [#"task:t.location={"name":"Garage"}"#])
        #expect(try await h.task("t")?.location == TaskLocation(name: "Garage"))
        await h.repository.flush()
        #expect(h.server.task("t")?["location"] == .object(["name": .string("Garage")]))

        // Linking a saved location copies its values and keeps the link.
        let place = try #require(try await h.store.placesSnapshot().first)
        let current = try #require(try await h.task("t"))
        let link = try #require(try Command.setLocation(current, toPlace: place, id: "c2"))
        try await h.repository.perform(link)
        await h.repository.flush()
        #expect(
            h.server.task("t")?["location"]
                == .object([
                    "name": .string("Gym"), "lat": .number(0.0303), "lon": .number(0.0404), "place_id": .string("gym"),
                ]))

        let undo = try await h.repository.undo("c2")
        #expect(try await h.store.pendingOps(.command(undo), limit: nil).map(\.field) == ["location"])
        await h.repository.flush()
        #expect(h.server.task("t")?["location"] == .object(["name": .string("Garage")]))

        // Clearing writes null.
        let latest = try #require(try await h.task("t"))
        let cleared = try #require(Command.setLocation(latest, to: nil, id: "c3"))
        try await h.repository.perform(cleared)
        #expect(try await ops(of: cleared, in: h) == ["task:t.location=null"])

        // A new task with a location sends it with the create; one without sends none.
        let new = TaskItem(id: "n", title: "New", location: TaskLocation(name: "Shed"), createdAt: h.clock.now)
        let create = Command.create(id: "c4", task: new)
        try await h.repository.perform(create)
        #expect(try await ops(of: create, in: h).contains(#"task:n.location={"name":"Shed"}"#))
        let (plain, plainCommand) = try await h.create("Plain")
        #expect(!(try await h.store.pendingOps(.command(plainCommand), limit: nil).contains { $0.field == "location" }))
        #expect(try await h.task(plain)?.location == nil)
    }

    @Test("Encrypted, unreadable and invalid locations are refused; no op is produced", arguments: StoreKind.allCases)
    func locationRefusals(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("sealed"), task("odd"), task("plain"), task("secret-title")]) { server in
            server.write("sealed", "location", .string("enc:v1:bG9jYXRpb24"), ts: 2)
            server.write("odd", "location", .object(["name": .string("Gym"), "floor": .number(2)]), ts: 2)
            server.write("secret-title", "title", .string("enc:v1:dGl0bGU"), ts: 2)
            server.write("place", "secret", "name", .string("enc:v1:bmFtZQ"), ts: 2)
        }
        let sealed = try #require(try await h.task("sealed"))
        #expect(sealed.location?.isEncrypted == true)
        try await expectRefused(
            try #require(Command.setLocation(sealed, to: TaskLocation(name: "Home"))), .encryptedValue, in: h)
        try await expectRefused(try #require(Command.setLocation(sealed, to: nil)), .encryptedValue, in: h)

        let odd = try #require(try await h.task("odd"))
        #expect(odd.location?.isReadable == false)
        try await expectRefused(
            try #require(Command.setLocation(odd, to: TaskLocation(name: "Home"))), .locationNotReadable, in: h)

        let plain = try #require(try await h.task("plain"))
        let farNorth = TaskLocation(coordinate: Coordinate(latitude: 91, longitude: 0))
        try await expectRefused(try #require(Command.setLocation(plain, to: farNorth)), .invalidLocation, in: h)
        let longName = TaskLocation(name: String(repeating: "x", count: TaskLocation.nameLimit + 1))
        try await expectRefused(try #require(Command.setLocation(plain, to: longName)), .invalidLocation, in: h)
        try await expectRefused(
            try #require(Command.setLocation(plain, to: .encrypted("enc:v1:bmV3"))), .encryptedValue, in: h)

        // A plaintext location next to an encrypted title would leak where the task is.
        let secretTitle = try #require(try await h.task("secret-title"))
        try await expectRefused(
            try #require(Command.setLocation(secretTitle, to: TaskLocation(name: "Home"))), .encryptedValue, in: h)

        // A saved location this client cannot read cannot be linked.
        let secret = try #require(try await h.store.placesSnapshot().first { $0.id == "secret" })
        #expect(throws: CommandError.unsupported("plain", .placeNotReadable)) {
            try Command.setLocation(plain, toPlace: secret)
        }
        #expect(h.server.register("task", "sealed", "location")?.ts == 2)
    }

    @Test("A series with open occurrence records keeps its location", arguments: StoreKind.allCases)
    func seriesLocation(kind: StoreKind) async throws {
        let h = try await pulled(
            kind, [task("series", "Study", due: .allDay(Self.day)), task("record", "Study", due: .allDay(Self.day))]
        ) { server in
            server.write("series", "recurrence", .string("every monday"), ts: 2)
            server.write("record", "series_id", .string("series"), ts: 2)
            server.write("record", "occurrence_date", .string("2026-03-09"), ts: 2)
        }
        let series = try #require(try await h.task("series"))
        try await expectRefused(
            try #require(Command.setLocation(series, to: TaskLocation(name: "Library"))),
            .recurringSeriesWithOpenOccurrences, in: h)
    }

    // MARK: - Location reminders

    @Test(
        "Add, change, dismiss, arm again and remove write only their fields; undo restores",
        arguments: StoreKind.allCases)
    func reminderOps(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t")])
        let stored = try #require(try await h.task("t"))
        let add = Command.addLocationReminder(to: stored, kind: .arrive, reminderID: "r", at: h.clock.now, id: "c1")
        try await h.repository.perform(add)
        #expect(
            try await ops(of: add, in: h) == [
                #"reminder:r.task_id="t""#, #"reminder:r.kind="arrive""#, "reminder:r.radius_m=150",
                "reminder:r.created_at=1773223200000", "reminder:r.deleted_at=null",
            ])
        #expect(try await h.store.remindersSnapshot(of: "t").map(\.id) == ["r"])
        await h.repository.flush()
        #expect(h.server.entity("reminder", "r")?["fire_at"] == nil, "never a fire_at")
        #expect(h.server.entity("reminder", "r")?["offset_minutes"] == nil, "never an offset")

        var current = try #require(try await reminder("r", in: h))
        let change = try #require(Command.changeLocationReminder(current, kind: .leave, radiusMeters: 1_000, id: "c2"))
        try await h.repository.perform(change)
        #expect(try await ops(of: change, in: h) == [#"reminder:r.kind="leave""#, "reminder:r.radius_m=1000"])

        current = try #require(try await reminder("r", in: h))
        h.clock.advance(by: 60)
        let dismiss = try #require(Command.dismissReminder(current, at: h.clock.now, id: "c3"))
        try await h.repository.perform(dismiss)
        #expect(try await ops(of: dismiss, in: h) == ["reminder:r.dismissed_at=1773223260000"])
        #expect(try await reminder("r", in: h)?.isDismissed == true)

        current = try #require(try await reminder("r", in: h))
        #expect(Command.dismissReminder(current, at: h.clock.now) == nil, "dismissed already")
        let rearm = try #require(Command.rearmReminder(current, id: "c4"))
        try await h.repository.perform(rearm)
        #expect(try await ops(of: rearm, in: h) == ["reminder:r.dismissed_at=null"])
        await h.repository.flush()
        #expect(h.server.entity("reminder", "r")?["dismissed_at"] == .null)
        #expect(h.server.entity("reminder", "r")?["kind"] == .string("leave"))
        #expect(h.server.entity("reminder", "r")?["radius_m"] == .number(1_000))

        current = try #require(try await reminder("r", in: h))
        let remove = Command.removeReminder(current, id: "c5")
        try await h.repository.perform(remove)
        #expect(try await ops(of: remove, in: h) == ["reminder:r.deleted_at=1773223260000"])
        #expect(try await h.store.remindersSnapshot(of: "t").isEmpty)
        await h.repository.flush()

        // Undo after the send restores it with deleted_at: null alone.
        let restore = try await h.repository.undo("c5")
        #expect(try await h.store.pendingOps(.command(restore), limit: nil).map(\.field) == ["deleted_at"])
        await h.repository.flush()
        #expect(h.server.entity("reminder", "r")?["deleted_at"] == .null)
        #expect(try await h.store.remindersSnapshot(of: "t").map(\.kind) == [.leave])

        // Undo of the change writes the old direction and radius back.
        let back = try await h.repository.undo("c2")
        #expect(try await h.store.pendingOps(.command(back), limit: nil).map(\.field) == ["kind", "radius_m"])
        await h.repository.flush()
        #expect(h.server.entity("reminder", "r")?["kind"] == .string("arrive"))
        #expect(h.server.entity("reminder", "r")?["radius_m"] == .number(150))
    }

    @Test(
        "A refused reminder change marks its task, is listed and can be discarded (#22)",
        arguments: StoreKind.allCases)
    func refusedReminderChange(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t"), task("other")])
        let stored = try #require(try await h.task("t"))
        let add = Command.addLocationReminder(to: stored, kind: .arrive, reminderID: "r", at: h.clock.now, id: "c1")
        try await h.repository.perform(add)
        await h.repository.flush()
        #expect(try await h.task("t")?.syncState == .synced)

        // The server refuses the next change of the reminder's radius.
        h.server.update { state in
            state.refuse = { $0.entity == "reminder" && $0.field == "radius_m" ? "invalid_reminder" : nil }
        }
        let current = try #require(try await reminder("r", in: h))
        let change = try #require(Command.changeLocationReminder(current, kind: .arrive, radiusMeters: 1_000, id: "c2"))
        try await h.repository.perform(change)
        #expect(try await h.task("t")?.syncState == .notSynced, "an unsent reminder change is the task's")
        await h.repository.flush()

        // The reminder shows the server's radius; the task says the change was refused,
        // in lists too, and only that task.
        #expect(try await reminder("r", in: h)?.radiusMeters == 150)
        #expect(try await h.task("t")?.syncState == .rejected(reason: "invalid_reminder"))
        #expect(try await h.repository.commandSyncStateSnapshot("c2") == .rejected(reason: "invalid_reminder"))
        let inbox = try await h.store.inboxSnapshot()
        #expect(inbox.first { $0.id == "t" }?.syncState == .rejected(reason: "invalid_reminder"))
        #expect(inbox.first { $0.id == "other" }?.syncState == .synced)

        let refused = try await h.repository.rejectedChanges()
        #expect(refused.map(\.taskID) == ["t"])
        #expect(refused.first?.reason == "invalid_reminder")
        #expect(refused.first?.fields == [])
        #expect(refused.first?.reminderFields == ["radius_m"])
        #expect(refused.first?.attempted == refused.first?.current, "reminder fields never touch the task")

        try await h.repository.discardRejectedChanges(of: "t")
        #expect(try await h.task("t")?.syncState == .synced)
        #expect(try await h.repository.rejectedChanges().isEmpty)
    }

    @Test("Undoing an unsent reminder cancels its ops; nothing reaches the server", arguments: StoreKind.allCases)
    func undoUnsentReminder(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t")])
        let stored = try #require(try await h.task("t"))
        let add = Command.addLocationReminder(to: stored, kind: .leave, reminderID: "r", at: h.clock.now, id: "c1")
        try await h.repository.perform(add)
        let undo = try await h.repository.undo("c1")
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.store.remindersSnapshot(of: "t").isEmpty)
        let sent = h.server.sentOps.count
        await h.repository.flush()
        #expect(h.server.sentOps.count == sent)
        #expect(h.server.entity("reminder", "r") == nil)

        // Redo creates it in full.
        let redo = try await h.repository.undo(undo)
        #expect(try await h.store.pendingOps(.command(redo), limit: nil).count == 5)
        await h.repository.flush()
        #expect(h.server.entity("reminder", "r")?["kind"] == .string("leave"))
    }

    @Test("Invalid radii, other kinds and pulled time reminders are refused", arguments: StoreKind.allCases)
    func reminderRefusals(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t")]) { server in
            for (id, kind) in [("relative", "relative"), ("legacy", nil), ("future", "geofence-v2")] {
                server.write("reminder", id, "task_id", .string("t"), ts: 1)
                if let kind { server.write("reminder", id, "kind", .string(kind), ts: 1) }
                server.write("reminder", id, "fire_at", .number(1_773_300_000_000), ts: 1)
            }
            server.write("reminder", "timed-arrive", "task_id", .string("t"), ts: 1)
            server.write("reminder", "timed-arrive", "kind", .string("arrive"), ts: 1)
            server.write("reminder", "timed-arrive", "radius_m", .number(150), ts: 1)
            server.write("reminder", "timed-arrive", "fire_at", .number(1_773_300_000_000), ts: 1)
            server.write("reminder", "wide", "task_id", .string("t"), ts: 1)
            server.write("reminder", "wide", "kind", .string("leave"), ts: 1)
            server.write("reminder", "wide", "radius_m", .number(9_000), ts: 1)
        }
        let stored = try #require(try await h.task("t"))
        for radius in [99, 5_001, 0] {
            try await expectRefused(
                Command.addLocationReminder(to: stored, kind: .arrive, radiusMeters: radius, at: h.clock.now),
                .invalidLocationReminder, in: h)
        }
        for timeKind in [ReminderKind.relative, .absolute, .deadline, .other("geofence-v2")] {
            try await expectRefused(
                Command.addLocationReminder(to: stored, kind: timeKind, at: h.clock.now), .notLocationReminder, in: h)
        }
        for id: ReminderID in ["relative", "legacy", "future"] {
            let pulled = try #require(try await reminder(id, in: h))
            try await expectRefused(
                try #require(Command.dismissReminder(pulled, at: h.clock.now)), .notLocationReminder, in: h)
            try await expectRefused(Command.removeReminder(pulled), .notLocationReminder, in: h)
            try await expectRefused(
                try #require(Command.changeLocationReminder(pulled, kind: .arrive)), .notLocationReminder, in: h)
        }
        let timed = try #require(try await reminder("timed-arrive", in: h))
        try await expectRefused(
            try #require(Command.changeLocationReminder(timed, radiusMeters: 300)), .invalidLocationReminder, in: h)
        let wide = try #require(try await reminder("wide", in: h))
        try await expectRefused(
            try #require(Command.dismissReminder(wide, at: h.clock.now)), .invalidLocationReminder, in: h)
        let arrive = try #require(try await h.store.remindersSnapshot(of: "t").first { $0.id == "timed-arrive" })
        try await expectRefused(
            try #require(Command.changeLocationReminder(arrive, kind: .relative)), .notLocationReminder, in: h)

        // A changed radius outside the range is refused for a valid reminder too.
        let add = Command.addLocationReminder(to: stored, kind: .arrive, reminderID: "ok", at: h.clock.now)
        try await h.repository.perform(add)
        let ok = try #require(try await reminder("ok", in: h))
        try await expectRefused(
            try #require(Command.changeLocationReminder(ok, radiusMeters: 5_001)), .invalidLocationReminder, in: h)
        #expect(h.server.register("reminder", "relative", "fire_at")?.ts == 1)
    }

    @Test(
        "A due change still moves relative reminders and refreshes their rows; location ones stay",
        arguments: StoreKind.allCases)
    func dueChangeKeepsLocationReminders(kind: StoreKind) async throws {
        let due = Due.floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30)
        let h = try await pulled(kind, [task("t", due: due)]) { server in
            server.write("reminder", "relative", "task_id", .string("t"), ts: 1)
            server.write("reminder", "relative", "kind", .string("relative"), ts: 1)
            server.write("reminder", "relative", "offset_minutes", .number(-15), ts: 1)
            server.write("reminder", "relative", "fire_at", .number(1_773_303_300_000), ts: 1)
            server.write("reminder", "arrive", "task_id", .string("t"), ts: 1)
            server.write("reminder", "arrive", "kind", .string("arrive"), ts: 1)
            server.write("reminder", "arrive", "radius_m", .number(200), ts: 1)
        }
        let stored = try #require(try await h.task("t"))
        var moved = stored
        // 13 March 09:00 Berlin = 08:00Z, minus 15 minutes (as in LiveDataSafetyTests).
        moved.due = .allDay(CalendarDay(year: 2026, month: 3, day: 13))
        let change = try #require(Command.update(stored, to: moved))
        try await h.repository.perform(change)
        let fields = try await h.store.pendingOps(.command(change.id), limit: nil).map { "\($0.entity).\($0.field)" }
        #expect(fields.contains("reminder:relative.fire_at"))
        #expect(!fields.contains { $0.hasPrefix("reminder:arrive") })
        #expect(
            try await reminder("relative", in: h)?.fireAt == Date(timeIntervalSince1970: 1_773_387_900),
            "the row follows the written fire_at")
        #expect(try await reminder("arrive", in: h)?.radiusMeters == 200)
    }

    @Test("A reminder command's sync state: confirmed, rejected by the server, cancelled", arguments: StoreKind.allCases)
    func reminderCommandOutcomes(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t")])
        let stored = try #require(try await h.task("t"))
        let add = Command.addLocationReminder(to: stored, kind: .arrive, reminderID: "r", at: h.clock.now, id: "c1")
        try await h.repository.perform(add)
        #expect(try await h.repository.commandSyncStateSnapshot("c1") == .pending)
        await h.repository.flush()
        #expect(try await h.repository.commandSyncStateSnapshot("c1") == .confirmed)

        h.server.update { state in state.refuse = { $0.entity == "reminder" ? "forbidden" : nil } }
        let current = try #require(try await reminder("r", in: h))
        let dismiss = try #require(Command.dismissReminder(current, at: h.clock.now, id: "c2"))
        try await h.repository.perform(dismiss)
        await h.repository.flush()
        #expect(try await h.repository.commandSyncStateSnapshot("c2") == .rejected(reason: "forbidden"))

        h.server.update { state in state.refuse = { _ in nil } }
        let remove = Command.removeReminder(try #require(try await reminder("r", in: h)), id: "c3")
        try await h.repository.perform(remove)
        try await h.repository.undo("c3")
        #expect(try await h.repository.commandSyncStateSnapshot("c3") == .cancelled)
    }

    // MARK: - Parity

    @Test("LiveRepository and FixtureRepository agree on locations and reminders", arguments: StoreKind.allCases)
    func fixtureParity(kind: StoreKind) async throws {
        typealias T = Fixtures.SampleTask
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(
                kind, tasks: data.tasks, projects: data.projects, places: data.places, reminders: data.reminders)
            let fixture = FixtureRepository(
                projects: data.projects, tasks: data.tasks, places: data.places, reminders: data.reminders,
                calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
            try await expectSame(h, fixture, data)

            let byID = Dictionary(uniqueKeysWithValues: data.tasks.map { ($0.id, $0) })
            let sample = { (task: T) throws -> TaskItem in try #require(byID[task.id(language)]) }
            let gymReminder = try #require(await fixture.reminder(Fixtures.SampleReminder.gymArrive.id(language)))
            let office = try #require(await fixture.reminder(Fixtures.SampleReminder.officeArrive.id(language)))
            let postOffice = try #require(data.places.first { $0.id == Fixtures.SamplePlace.postOffice.id(language) })
            let commands: [Command] = [
                try Command.setLocation(try sample(.buyMilk), toPlace: postOffice, id: "c1"),
                Command.setLocation(try sample(.renewPassport), to: nil, id: "c2"),
                Command.addLocationReminder(
                    to: try sample(.buyMilk), kind: .arrive, radiusMeters: 300, reminderID: "new", at: h.clock.now,
                    id: "c3"),
                Command.changeLocationReminder(gymReminder, kind: .leave, radiusMeters: 500, id: "c4"),
                Command.rearmReminder(office, id: "c5"),
                Command.removeReminder(gymReminder, id: "c6"),
            ].compactMap { $0 }
            #expect(commands.count == 6)
            for command in commands {
                try await h.repository.perform(command)
                try await fixture.perform(command)
            }
            try await expectSame(h, fixture, data)
            for undone: CommandID in ["c6", "c2"] {
                try await h.repository.undo(undone)
                try await fixture.undo(undone)
            }
            try await expectSame(h, fixture, data)
        }
    }

    /// Saved locations, task locations and each task's reminders agree.
    private func expectSame(
        _ h: Harness, _ fixture: FixtureRepository, _ data: FixtureDataset,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let expectedPlaces = await fixture.placesSnapshot()
        #expect(
            await firstValue(from: h.repository.places()) { $0 == expectedPlaces } != nil, "places",
            sourceLocation: sourceLocation)
        for task in data.tasks {
            #expect(
                try await h.task(task.id)?.location == (await fixture.task(task.id))?.location,
                "location of \(task.id)", sourceLocation: sourceLocation)
            let expected = await fixture.remindersSnapshot(of: task.id)
            #expect(
                await firstValue(from: h.repository.reminders(of: task.id)) { $0 == expected } != nil,
                "reminders of \(task.id)", sourceLocation: sourceLocation)
        }
    }
}
