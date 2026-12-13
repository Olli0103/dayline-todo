import Foundation
import Testing
@testable import OpenTodoModel

private let t0 = Date(timeIntervalSince1970: 1_773_223_200)
private let point = Coordinate(latitude: 0.0303, longitude: 0.0404)

private func json(_ text: String) throws -> RawJSON {
    try JSONDecoder().decode(RawJSON.self, from: Data(text.utf8))
}

private func task(location: TaskLocation? = nil, title: String = "Pick up the parcel") -> TaskItem {
    TaskItem(id: "task-1", title: title, location: location, createdAt: t0, position: 1)
}

private let gym = Place(
    id: "place-gym", name: "Gym", address: "5 Sample Road, Sampletown", geo: .coordinate(point), position: 1,
    createdAt: t0)

/// WP-45 (issue #92): the task location, saved locations and their wire values.
@Suite("Task location and saved locations")
struct LocationTests {
    @Test("A location object round-trips through its wire value")
    func wireRoundTrip() throws {
        let location = TaskLocation(name: "Post office", address: "1 Example Street", coordinate: point, placeID: "p1")
        let data = try JSONEncoder().encode(location)
        #expect(try JSONDecoder().decode(TaskLocation.self, from: data) == location)
        let wire = try json(
            #"{"name":"Post office","address":"1 Example Street","lat":0.0303,"lon":0.0404,"place_id":"p1"}"#)
        #expect(TaskLocation(wire: wire) == location)
        #expect(location.isReadable && !location.isEncrypted && location.isValidForWriting)
    }

    @Test("null is no location; a ciphertext is kept as encrypted; anything else as unreadable")
    func sealedValues() throws {
        #expect(TaskLocation(wire: .null) == nil)
        let encrypted = try #require(TaskLocation(wire: .string("enc:v1:abc")))
        #expect(encrypted.isEncrypted && !encrypted.isReadable)
        #expect(encrypted.wire == .string("enc:v1:abc"))
        #expect(encrypted.name == nil && encrypted.coordinate == nil)
        // "no other members are present" / lat and lon "both present or both absent" /
        // ranges / at least one of name, address or a coordinate pair.
        for text in [
            #"{"name":"A","floor":2}"#, #"{"lat":10}"#, #"{"lat":91,"lon":0}"#, #"{"lat":0,"lon":181}"#, "{}",
            #"{"name":3}"#, #""plain text""#, "42", "[1,2]",
        ] {
            let value = try json(text)
            let location = try #require(TaskLocation(wire: value), "\(text)")
            #expect(!location.isReadable && !location.isEncrypted, "\(text)")
            // Kept exactly as it came, so it can never be rewritten differently.
            #expect(location.wire == value, "\(text)")
        }
    }

    @Test("Writing a location follows upstream's validation")
    func validation() {
        #expect(TaskLocation(name: "Garage").isValidForWriting)
        #expect(TaskLocation(address: "1 Example Street").isValidForWriting)
        #expect(TaskLocation(coordinate: point).isValidForWriting)
        #expect(!TaskLocation().isValidForWriting)
        #expect(!TaskLocation(name: "").isValidForWriting)
        #expect(!TaskLocation(placeID: "p1").isValidForWriting, "a link alone has no value to show")
        #expect(TaskLocation(name: String(repeating: "a", count: 200)).isValidForWriting)
        #expect(!TaskLocation(name: String(repeating: "a", count: 201)).isValidForWriting)
        #expect(TaskLocation(address: String(repeating: "b", count: 500)).isValidForWriting)
        #expect(!TaskLocation(address: String(repeating: "b", count: 501)).isValidForWriting)
        #expect(!TaskLocation(coordinate: Coordinate(latitude: -90.5, longitude: 0)).isValidForWriting)
        #expect(!TaskLocation(coordinate: Coordinate(latitude: 0, longitude: .nan)).isValidForWriting)
        #expect(!TaskLocation(name: "A", placeID: "not a well formed id").isValidForWriting)
        #expect(!TaskLocation.encrypted("enc:v1:abc").isValidForWriting)
    }

    @Test("Typed input is trimmed; nothing typed is no location")
    func typed() {
        #expect(TaskLocation.typed(name: "  Garage \n", address: "   ") == TaskLocation(name: "Garage"))
        #expect(TaskLocation.typed(name: " ", address: "") == nil)
        #expect(TaskLocation.typed(coordinate: point) == TaskLocation(coordinate: point))
    }

    @Test("Linking a saved location copies its values; a deleted or encrypted one cannot be copied")
    func copyingPlace() {
        #expect(
            TaskLocation(copying: gym)
                == TaskLocation(
                    name: "Gym", address: "5 Sample Road, Sampletown", coordinate: point, placeID: "place-gym"))
        var deleted = gym
        deleted.deletedAt = t0
        #expect(TaskLocation(copying: deleted) == nil)
        var encrypted = gym
        encrypted.name = "enc:v1:xyz"
        #expect(encrypted.isEncrypted && !encrypted.isReadable)
        #expect(TaskLocation(copying: encrypted) == nil)
        var unreadableGeo = gym
        unreadableGeo.geo = .unreadable(.string("north"))
        #expect(!unreadableGeo.isReadable)
        #expect(TaskLocation(copying: unreadableGeo) == nil)
    }

    @Test("A linked location shows the place's current values while it exists, its own otherwise")
    func resolved() throws {
        let linked = try #require(TaskLocation(copying: gym))
        var moved = gym
        moved.name = "Gym (new hall)"
        moved.geo = .coordinate(Coordinate(latitude: 0.04, longitude: 0.05))
        moved.address = nil
        let shown = linked.resolved(with: [moved])
        #expect(shown.name == "Gym (new hall)" && shown.address == nil)
        #expect(shown.coordinate == Coordinate(latitude: 0.04, longitude: 0.05))
        #expect(shown.placeID == gym.id)

        var deleted = moved
        deleted.deletedAt = t0
        #expect(linked.resolved(with: [deleted]) == linked, "Delete it, and the tasks keep the address they had")
        #expect(linked.resolved(with: [Place]()) == linked)

        var encrypted = moved
        encrypted.address = "enc:v1:qq"
        #expect(linked.resolved(with: [encrypted]).isEncrypted)
        let typed = TaskLocation(name: "Garage")
        #expect(typed.resolved(with: [moved]) == typed)
    }

    @Test("A saved location's geo: a point, a ciphertext, or kept as unreadable")
    func placeGeo() throws {
        #expect(
            PlaceGeo(wire: try json(#"{"lat":1.5,"lon":-2}"#)) == .coordinate(Coordinate(latitude: 1.5, longitude: -2)))
        #expect(PlaceGeo(wire: .string("enc:v1:g")) == .encrypted("enc:v1:g"))
        #expect(PlaceGeo(wire: .null) == nil)
        let odd = try json(#"{"lat":1,"lon":2,"alt":3}"#)
        #expect(PlaceGeo(wire: odd) == .unreadable(odd))
        #expect(PlaceGeo(wire: try json(#"{"lat":100,"lon":2}"#)) != nil)
        #expect(PlaceGeo(wire: try json(#"{"lat":100,"lon":2}"#))?.wire == (try json(#"{"lat":100,"lon":2}"#)))
        let places = [
            Place(id: "b", name: "B", position: 2), Place(id: "a2", name: "A2", position: 1),
            Place(id: "a1", name: "A1", position: 1),
        ]
        #expect(places.sortedForList().map(\.id) == ["a1", "a2", "b"])
    }

    // MARK: - Commands and refusals

    @Test("Setting, changing and clearing a location is one update; undo writes the old value back")
    func setLocation() throws {
        let plain = task()
        let set = try #require(Command.setLocation(plain, to: TaskLocation(name: "Garage"), id: "c1"))
        guard case let .update(_, _, changes) = set else { Issue.record("not an update"); return }
        #expect(changes == TaskChanges(location: FieldChange(old: nil, new: TaskLocation(name: "Garage"))))
        let located = try set.apply(to: plain, at: t0)
        #expect(located.location == TaskLocation(name: "Garage"))
        #expect(try set.inverse.apply(to: located, at: t0) == plain)
        #expect(Command.setLocation(located, to: TaskLocation(name: "Garage")) == nil)
        let cleared = try #require(Command.setLocation(located, to: nil))
        #expect(try cleared.apply(to: located, at: t0).location == nil)

        let linked = try #require(try Command.setLocation(plain, toPlace: gym, id: "c2"))
        #expect(try linked.apply(to: plain, at: t0).location?.placeID == gym.id)
        var encrypted = gym
        encrypted.geo = .encrypted("enc:v1:g")
        #expect(throws: CommandError.unsupported(plain.id, .placeNotReadable)) {
            try Command.setLocation(plain, toPlace: encrypted)
        }
    }

    @Test("Location writes this client refuses")
    func refusals() throws {
        func refusal(_ command: Command?, on current: TaskItem) throws -> UnsupportedWrite? {
            let command = try #require(command)
            do {
                _ = try command.apply(to: current, at: t0)
                return nil
            } catch let CommandError.unsupported(_, reason) {
                return reason
            }
        }
        let encrypted = task(location: .encrypted("enc:v1:abc"))
        #expect(
            try refusal(Command.setLocation(encrypted, to: TaskLocation(name: "Garage")), on: encrypted)
                == .encryptedValue)
        #expect(try refusal(Command.setLocation(encrypted, to: nil), on: encrypted) == .encryptedValue)
        let unreadable = task(location: .unreadable(.object(["floor": .number(2)])))
        #expect(try refusal(Command.setLocation(unreadable, to: nil), on: unreadable) == .locationNotReadable)
        let plain = task()
        #expect(try refusal(Command.setLocation(plain, to: TaskLocation()), on: plain) == .invalidLocation)
        #expect(
            try refusal(
                Command.setLocation(plain, to: TaskLocation(name: String(repeating: "x", count: 201))), on: plain)
                == .invalidLocation)
        #expect(try refusal(Command.setLocation(plain, to: .encrypted("enc:v1:z")), on: plain) == .encryptedValue)
        #expect(try refusal(Command.setLocation(plain, to: .unreadable(.number(1))), on: plain) == .locationNotReadable)
        // An encrypted title means an encrypted account: a plaintext location would be
        // stored readable; clearing (null) carries no content.
        let encryptedAccount = task(title: "enc:v1:title")
        #expect(
            try refusal(Command.setLocation(encryptedAccount, to: TaskLocation(name: "Garage")), on: encryptedAccount)
                == .encryptedValue)
        let encryptedAccountWithLocation = task(location: TaskLocation(name: "Old"), title: "enc:v1:title")
        #expect(
            try refusal(Command.setLocation(encryptedAccountWithLocation, to: nil), on: encryptedAccountWithLocation)
                == nil)
        // A valid change of a readable location is a plain write.
        let located = task(location: TaskLocation(name: "Garage"))
        #expect(try refusal(Command.setLocation(located, to: TaskLocation(coordinate: point)), on: located) == nil)

        // A new task's location is checked too.
        let invalidNew = task(location: TaskLocation(coordinate: Coordinate(latitude: 95, longitude: 0)))
        #expect(throws: CommandError.unsupported(invalidNew.id, .invalidLocation)) {
            try Command.create(id: "c", task: invalidNew).apply(to: nil, at: t0)
        }
        let validNew = task(location: TaskLocation(name: "Garage"))
        #expect(try Command.create(id: "c", task: validNew).apply(to: nil, at: t0) == validNew)
    }
}

/// WP-45 (issue #92): the reminder model with all five kinds, and the location reminder
/// commands.
@Suite("Reminders")
struct ReminderModelTests {
    private let located = task(location: TaskLocation(name: "Gym", coordinate: point))

    private func reminder(
        _ kind: ReminderKind?, radius: Int? = 150, offset: Int? = nil, fireAt: Date? = nil, dismissed: Date? = nil
    ) -> Reminder {
        Reminder(
            id: "r1", taskID: "task-1", kind: kind, offsetMinutes: offset, fireAt: fireAt, radiusMeters: radius,
            dismissedAt: dismissed, createdAt: t0)
    }

    @Test("All five kinds and unknown ones keep their wire value")
    func kinds() throws {
        for raw in ["relative", "absolute", "deadline", "arrive", "leave", "someday-later"] {
            let kind = ReminderKind(rawValue: raw)
            #expect(kind.rawValue == raw)
            #expect(try JSONDecoder().decode(ReminderKind.self, from: JSONEncoder().encode(kind)) == kind)
        }
        #expect(ReminderKind(rawValue: "someday-later") == .other("someday-later"))
        #expect(ReminderKind.arrive.isLocation && ReminderKind.leave.isLocation)
        #expect(![ReminderKind.relative, .absolute, .deadline, .other("x")].contains { $0.isLocation })
    }

    @Test("A location reminder has a radius of 100 to 5000 and never a firing time or offset")
    func validity() {
        #expect(reminder(.arrive).isValidLocationReminder)
        #expect(reminder(.leave, radius: 100).isValidLocationReminder)
        #expect(reminder(.leave, radius: 5_000).isValidLocationReminder)
        #expect(!reminder(.leave, radius: 99).isValidLocationReminder)
        #expect(!reminder(.leave, radius: 5_001).isValidLocationReminder)
        #expect(!reminder(.arrive, radius: nil).isValidLocationReminder)
        #expect(!reminder(.arrive, fireAt: t0).isValidLocationReminder)
        #expect(!reminder(.arrive, offset: 0).isValidLocationReminder)
        #expect(!reminder(.relative, offset: -15).isValidLocationReminder)
        #expect(Reminder.defaultRadius == 150 && Reminder.radiusRange == 100...5_000)
    }

    @Test("Armed: a live, undismissed location reminder of an open task whose location has a point")
    func armed() {
        let places: [PlaceID: Place] = [gym.id: gym]
        #expect(reminder(.arrive).isArmed(task: located, places: places))
        #expect(!reminder(.arrive, dismissed: t0).isArmed(task: located, places: places))
        var deleted = reminder(.arrive)
        deleted.deletedAt = t0
        #expect(!deleted.isArmed(task: located, places: places))
        #expect(!reminder(.relative, offset: 0).isArmed(task: located, places: places))
        var done = located
        done.completedAt = t0
        #expect(!reminder(.arrive).isArmed(task: done, places: places))
        #expect(
            !reminder(.arrive).isArmed(task: task(location: TaskLocation(address: "1 Example Street")), places: places),
            "An address alone has no point")
        #expect(!reminder(.arrive).isArmed(task: task(), places: places))
        #expect(!reminder(.arrive).isArmed(task: task(location: .encrypted("enc:v1:l")), places: places))
        // A linked location without its own point uses the place's current point.
        let linkedNoPoint = task(location: TaskLocation(name: "Gym", placeID: gym.id))
        #expect(reminder(.leave).isArmed(task: linkedNoPoint, places: places))
        #expect(!reminder(.leave).isArmed(task: linkedNoPoint, places: [:]))
    }

    @Test("Add, change, dismiss, arm again and remove; each inverse restores the reminder")
    func commands() throws {
        let add = Command.addLocationReminder(to: located, kind: .arrive, reminderID: "r1", at: t0, id: "a")
        #expect(add.taskID == located.id && add.reminderID == "r1" && add.kind == .addReminder)
        let added = try #require(try add.applyToReminder(nil, at: t0))
        #expect(added == reminder(.arrive))
        #expect(try add.apply(to: located, at: t0) == located)

        let change = try #require(Command.changeLocationReminder(added, kind: .leave, radiusMeters: 300, id: "u"))
        let changed = try #require(try change.applyToReminder(added, at: t0))
        #expect(changed.kind == .leave && changed.radiusMeters == 300)
        #expect(try change.inverse.applyToReminder(changed, at: t0) == added)
        #expect(Command.changeLocationReminder(added, kind: .arrive, radiusMeters: 150) == nil)

        let dismiss = try #require(Command.dismissReminder(changed, at: t0, id: "d"))
        let dismissed = try #require(try dismiss.applyToReminder(changed, at: t0))
        #expect(dismissed.dismissedAt == t0)
        #expect(Command.dismissReminder(dismissed, at: t0) == nil)
        #expect(Command.rearmReminder(changed) == nil)
        let rearm = try #require(Command.rearmReminder(dismissed, id: "r"))
        #expect(try rearm.applyToReminder(dismissed, at: t0) == changed)
        #expect(rearm.inverse == dismiss.withID(rearm.id.inverse))

        let remove = Command.removeReminder(changed, id: "x")
        let removed = try #require(try remove.applyToReminder(changed, at: t0))
        #expect(removed.deletedAt == t0)
        #expect(try remove.inverse.applyToReminder(removed, at: t0) == changed)
    }

    @Test("Reminder commands that do not fit the state throw")
    func stateErrors() throws {
        let existing = reminder(.arrive)
        #expect(throws: CommandError.reminderAlreadyExists("r1")) {
            try Command.addReminder(id: "a", reminder: existing).applyToReminder(existing, at: t0)
        }
        #expect(throws: CommandError.reminderNotFound("r1")) {
            try Command.removeReminder(existing).applyToReminder(nil, at: t0)
        }
        var tombstone = existing
        tombstone.deletedAt = t0
        #expect(throws: CommandError.reminderNotFound("r1")) {
            try #require(Command.dismissReminder(existing, at: t0)).applyToReminder(tombstone, at: t0)
        }
        var otherTask = existing
        otherTask.taskID = "task-2"
        #expect(throws: CommandError.reminderNotFound("r1")) {
            try Command.removeReminder(existing).applyToReminder(otherTask, at: t0)
        }
        // A reminder command needs its task.
        var deletedTask = located
        deletedTask.deletedAt = t0
        #expect(throws: CommandError.taskNotFound(located.id)) {
            try Command.addLocationReminder(to: located, kind: .arrive, at: t0).apply(to: deletedTask, at: t0)
        }
    }

    @Test("Reminder writes this client refuses")
    func refusals() throws {
        func refusal(_ command: Command?, on current: Reminder?) throws -> UnsupportedWrite? {
            let command = try #require(command)
            do {
                _ = try command.applyToReminder(current, at: t0)
                return nil
            } catch let CommandError.unsupported(_, reason) {
                return reason
            }
        }
        // Only location kinds are added.
        for kind in [ReminderKind.relative, .absolute, .deadline, .other("x")] {
            #expect(
                try refusal(.addLocationReminder(to: located, kind: kind, reminderID: "r1", at: t0), on: nil)
                    == .notLocationReminder)
        }
        #expect(
            try refusal(
                .addLocationReminder(to: located, kind: .arrive, radiusMeters: 99, reminderID: "r1", at: t0), on: nil)
                == .invalidLocationReminder)
        #expect(
            try refusal(
                .addLocationReminder(to: located, kind: .leave, radiusMeters: 5_001, reminderID: "r1", at: t0), on: nil)
                == .invalidLocationReminder)

        // Time-based reminders are not changed, dismissed, armed again or removed here.
        let relative = reminder(.relative, radius: nil, offset: -15, fireAt: t0)
        #expect(try refusal(Command.dismissReminder(relative, at: t0), on: relative) == .notLocationReminder)
        #expect(try refusal(.removeReminder(relative), on: relative) == .notLocationReminder)
        var dismissedRelative = relative
        dismissedRelative.dismissedAt = t0
        #expect(try refusal(Command.rearmReminder(dismissedRelative), on: dismissedRelative) == .notLocationReminder)
        let unknown = reminder(.other("geofence-v2"))
        #expect(
            try refusal(Command.changeLocationReminder(unknown, radiusMeters: 200), on: unknown) == .notLocationReminder
        )

        // A location reminder is never turned into another kind.
        let arrive = reminder(.arrive)
        #expect(
            try refusal(Command.changeLocationReminder(arrive, kind: .relative), on: arrive) == .notLocationReminder)
        #expect(
            try refusal(Command.changeLocationReminder(arrive, radiusMeters: 50), on: arrive)
                == .invalidLocationReminder)
        // A stored location reminder that breaks upstream's rule is left alone.
        let broken = reminder(.arrive, fireAt: t0)
        #expect(try refusal(Command.dismissReminder(broken, at: t0), on: broken) == .invalidLocationReminder)
        #expect(try refusal(.removeReminder(broken), on: broken) == nil, "removing it writes only deleted_at")
        // The checks run against the stored state, not the command's copy.
        #expect(
            try refusal(Command.changeLocationReminder(arrive, radiusMeters: 300), on: broken)
                == .invalidLocationReminder)
    }

    @Test("ReminderChanges: diff, apply and inverse")
    func changes() {
        let old = reminder(.arrive)
        var new = old
        new.kind = .leave
        new.dismissedAt = t0
        let changes = ReminderChanges(from: old, to: new)
        #expect(changes.kind == FieldChange(old: .arrive, new: .leave))
        #expect(changes.radiusMeters == nil)
        #expect(changes.dismissedAt == FieldChange(old: nil, new: t0))
        var applied = old
        changes.apply(to: &applied)
        #expect(applied == new)
        changes.inverse.apply(to: &applied)
        #expect(applied == old)
        #expect(ReminderChanges(from: old, to: old).isEmpty)
    }

    @Test("Reminders list by creation time, then ID")
    func order() {
        let reminders = [
            Reminder(id: "b", taskID: "t", kind: .arrive, createdAt: t0),
            Reminder(id: "c", taskID: "t", kind: .arrive, createdAt: nil),
            Reminder(id: "a", taskID: "t", kind: .arrive, createdAt: t0),
        ]
        #expect(reminders.sortedForList().map(\.id) == ["c", "a", "b"])
    }
}
