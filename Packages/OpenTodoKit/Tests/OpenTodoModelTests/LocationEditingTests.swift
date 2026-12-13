import Foundation
import Testing
@testable import OpenTodoModel

/// Issue #93 (location reminders, part 2): the rules of the Where editor and the reminder
/// form, as upstream v1.15.0's web app has them (web/src/lib/locations.ts, geofences.ts,
/// reminders.ts).
@Suite("Location editing")
struct LocationEditingTests {
    private let now = Date(timeIntervalSince1970: 1_773_223_200)

    // MARK: Coordinates

    @Test(
        "Typed coordinates are read as upstream's parseCoordinates reads them",
        arguments: [
            ("45.4642, 9.19", 45.4642, 9.19),
            ("45.4642 9.19", 45.4642, 9.19),
            ("45.4642,9.19", 45.4642, 9.19),
            ("  -33.8688 ,  151.2093 ", -33.8688, 151.2093),
            ("45,4642; 9,19", 45.4642, 9.19),
            ("1,2", 1, 2),
            ("45.12345678, 9.1", 45.123457, 9.1),
            ("90, 180", 90, 180),
        ])
    func parses(text: String, latitude: Double, longitude: Double) throws {
        let coordinate = try #require(Coordinate(parsing: text))
        #expect(coordinate == Coordinate(latitude: latitude, longitude: longitude))
    }

    @Test(
        "Text that is not a pair in range is not coordinates",
        arguments: [
            "", "Garage", "45.4642", "91, 9", "45, 181", "1234, 5", "45., 9", "45 , , 9", "45; 9; 1", "Post office 1",
            "45.4642, 9.19 Milan", "--1, 2",
        ])
    func rejects(text: String) {
        #expect(Coordinate(parsing: text) == nil)
    }

    @Test("Coordinates are written as typed: six decimals at most, no trailing zeros, any locale")
    func typedText() {
        #expect(Coordinate(latitude: 45.4642, longitude: 9.19).typedText == "45.4642, 9.19")
        #expect(Coordinate(latitude: 45.123456789, longitude: -0.0000001).typedText == "45.123457, 0")
        #expect(Coordinate(latitude: 0.00001, longitude: 10).typedText == "0.00001, 10")
        #expect(Coordinate(latitude: -33.5, longitude: 151).typedText == "-33.5, 151")
    }

    // MARK: Locations

    @Test("A location reads as its name, else its address, else its coordinates")
    func label() {
        let point = Coordinate(latitude: 1.5, longitude: 2.25)
        #expect(TaskLocation(name: "Gym", address: "5 Sample Road", coordinate: point).label == "Gym")
        #expect(TaskLocation(address: "5 Sample Road", coordinate: point).label == "5 Sample Road")
        #expect(TaskLocation(coordinate: point).label == "1.5, 2.25")
        #expect(TaskLocation.encrypted("enc:v1:abc").label == nil)
    }

    @Test("A typed or picked location is trimmed, cut to the server's limits and rounded")
    func bounded() throws {
        #expect(TaskLocation.bounded(name: "  ", address: "") == nil)
        let long = String(repeating: "a", count: 199) + "😀b"
        let location = try #require(
            TaskLocation.bounded(
                name: " \(long) ", address: String(repeating: "x", count: 600),
                coordinate: Coordinate(latitude: 1.23456789, longitude: 2)))
        // The emoji is two UTF-16 units and would pass 200: it is left out whole.
        #expect(location.name == String(repeating: "a", count: 199))
        #expect(location.address?.count == TaskLocation.addressLimit)
        #expect(location.coordinate == Coordinate(latitude: 1.234568, longitude: 2))
        #expect(location.isValidForWriting)
        #expect(TaskLocation.bounded(coordinate: Coordinate(latitude: 100, longitude: 0)) == nil)
    }

    @Test("A search result becomes the task's location with its name, address and point")
    func searchResult() {
        let result = PlaceSearchResult(
            name: "Post office", address: "1 Example Street",
            coordinate: Coordinate(latitude: 0.0101, longitude: 0.0202))
        #expect(
            result.location
                == TaskLocation(
                    name: "Post office", address: "1 Example Street",
                    coordinate: Coordinate(latitude: 0.0101, longitude: 0.0202)))
    }

    @Test("The location can be edited unless it or the account is encrypted, or it can't be read")
    func canEditLocation() {
        var task = TaskItem(id: "t", title: "Task", createdAt: now)
        #expect(task.canEditLocation)
        task.location = TaskLocation(name: "Garage")
        #expect(task.canEditLocation)
        task.location = .encrypted("enc:v1:abc")
        #expect(!task.canEditLocation)
        task.location = .unreadable(.object(["zoom": .number(3)]))
        #expect(!task.canEditLocation)
        task.location = nil
        task.title = "enc:v1:abc"
        #expect(!task.canEditLocation)
    }

    // MARK: Reminder form

    @Test("A new reminder starts at 150 m; the slider moves in steps of 50 m within 100 m to 5 km")
    func radius() {
        var draft = LocationReminderDraft(kind: .leave)
        #expect(draft.kind == .leave)
        #expect(draft.radiusMeters == 150)
        #expect(LocationReminderDraft.presets == [100, 150, 300, 500, 1_000])
        draft.setSliderValue(1_234)
        #expect(draft.radiusMeters == 1_250)
        draft.setSliderValue(20)
        #expect(draft.radiusMeters == 100)
        draft.setSliderValue(9_000)
        #expect(draft.radiusMeters == 5_000)
        draft.setSliderValue(.nan)
        #expect(draft.radiusMeters == 5_000)
        draft.setRadius(300)
        #expect(draft.radiusMeters == 300)
        #expect(LocationReminderDraft(kind: .relative).kind == .arrive)
    }

    @Test("Editing a reminder starts from its direction and its radius within range")
    func editing() {
        let reminder = Reminder(id: "r", taskID: "t", kind: .leave, radiusMeters: 7_000)
        #expect(LocationReminderDraft(editing: reminder) == {
            var draft = LocationReminderDraft(kind: .leave)
            draft.setRadius(5_000)
            return draft
        }())
        #expect(LocationReminderDraft(editing: Reminder(id: "r", taskID: "t", kind: .arrive)).radiusMeters == 150)
    }

    @Test("Adding writes an arrive or leave reminder with the radius and no time")
    func add() throws {
        let task = TaskItem(id: "t", title: "Task", createdAt: now)
        var draft = LocationReminderDraft(kind: .leave)
        draft.setRadius(500)
        let command = draft.addCommand(to: task, at: now, reminderID: "r")
        guard case let .addReminder(_, reminder) = command else {
            Issue.record("expected addReminder, got \(command)")
            return
        }
        #expect(reminder == Reminder(id: "r", taskID: "t", kind: .leave, radiusMeters: 500, createdAt: now))
        #expect(reminder.isValidLocationReminder)
    }

    @Test("A new direction or radius changes those and arms a dismissed reminder again; no change, no command")
    func change() throws {
        let dismissed = Reminder(
            id: "r", taskID: "t", kind: .arrive, radiusMeters: 150, dismissedAt: now, createdAt: now)
        var draft = LocationReminderDraft(editing: dismissed)
        #expect(draft.changeCommand(for: dismissed) == nil)
        draft.setRadius(300)
        let command = try #require(draft.changeCommand(for: dismissed, id: "c"))
        #expect(
            command
                == .updateReminder(
                    id: "c", taskID: "t", reminderID: "r",
                    changes: ReminderChanges(
                        radiusMeters: FieldChange(old: 150, new: 300), dismissedAt: FieldChange(old: now, new: nil))))
        let armed = Reminder(id: "r", taskID: "t", kind: .arrive, radiusMeters: 150, createdAt: now)
        draft = LocationReminderDraft(editing: armed)
        draft.kind = .leave
        #expect(
            try #require(draft.changeCommand(for: armed, id: "c"))
                == .updateReminder(
                    id: "c", taskID: "t", reminderID: "r",
                    changes: ReminderChanges(kind: FieldChange(old: .arrive, new: .leave))))
    }

    @Test("At a place is offered only for an open task whose location has a point")
    func availability() {
        let gym = Place(id: "gym", name: "Gym", geo: .coordinate(Coordinate(latitude: 1, longitude: 2)))
        let office = Place(id: "office", name: "Office", address: "10 Placeholder Avenue")
        let places = [gym.id: gym, office.id: office]
        var task = TaskItem(id: "t", title: "Task", createdAt: now)
        #expect(LocationReminderAvailability(task: task, places: places) == .needsPoint)
        task.location = TaskLocation(address: "1 Example Street")
        #expect(LocationReminderAvailability(task: task, places: places) == .needsPoint)
        task.location = TaskLocation(copying: office)
        #expect(LocationReminderAvailability(task: task, places: places) == .needsPoint)
        task.location = TaskLocation(name: "Gym", placeID: gym.id)
        #expect(LocationReminderAvailability(task: task, places: places) == .available)
        task.location = .encrypted("enc:v1:abc")
        #expect(LocationReminderAvailability(task: task, places: places) == .locationNotReadable)
        task.location = TaskLocation(coordinate: Coordinate(latitude: 1, longitude: 2))
        #expect(LocationReminderAvailability(task: task, places: places) == .available)
        task.completedAt = now
        #expect(LocationReminderAvailability(task: task, places: places) == .taskDone)
    }
}
