import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// When a crossing fires, the hourly limit and the log on the device (WP-46; upstream
/// docs/location-reminders.md v1.15.0: "Every time you cross the circle in the reminder's
/// direction it fires again, at most once an hour").
@Suite("Location reminder firings")
struct LocationReminderFiringsTests {
    @Test("Only a change of side in the reminder's direction fires")
    func crossings() {
        func evaluate(_ new: RegionState?, from previous: RegionState?, _ direction: LocationReminderDirection)
            -> LocationCrossing.Outcome
        {
            LocationCrossing.evaluate(
                new: new, previous: previous, direction: direction, lastFired: nil, now: reminderNow)
        }
        #expect(evaluate(.inside, from: .outside, .arrive) == .fire)
        #expect(evaluate(.outside, from: .inside, .leave) == .fire)
        #expect(evaluate(.outside, from: .inside, .arrive) == .ignored, "leaving does not fire an arrive reminder")
        #expect(evaluate(.inside, from: .outside, .leave) == .ignored)
        #expect(evaluate(.inside, from: .inside, .arrive) == .ignored, "the same side again")
        #expect(evaluate(.inside, from: nil, .arrive) == .ignored, "the first report of a new circle is no crossing")
        #expect(evaluate(nil, from: .outside, .arrive) == .ignored, "an unknown side")
    }

    @Test("At most once an hour per reminder")
    func hourly() {
        func evaluate(lastFired: Date?) -> LocationCrossing.Outcome {
            LocationCrossing.evaluate(
                new: .inside, previous: .outside, direction: .arrive, lastFired: lastFired, now: reminderNow)
        }
        #expect(evaluate(lastFired: nil) == .fire)
        #expect(evaluate(lastFired: reminderNow.adding(minutes: -10)) == .throttled)
        #expect(evaluate(lastFired: reminderNow.adding(minutes: -59.9)) == .throttled)
        #expect(evaluate(lastFired: reminderNow.adding(minutes: -60)) == .fire)
        #expect(evaluate(lastFired: reminderNow.adding(minutes: 30)) == .fire, "a clock set back holds nothing back")
    }

    @Test("Pruning keeps the sides of watched circles and firings of the last hour")
    func prune() {
        var log = LocationFiringLog(
            lastFired: ["recent": reminderNow.adding(minutes: -30), "old": reminderNow.adding(minutes: -61)],
            states: ["watched": .inside, "dropped": .outside])
        log.prune(watched: ["watched"], now: reminderNow)
        #expect(log.lastFired == ["recent": reminderNow.adding(minutes: -30)])
        #expect(log.states == ["watched": .inside])
        #expect(log.lastFired("recent") == reminderNow.adding(minutes: -30))
        #expect(log.state("watched") == .inside)
    }

    @Test("The file store keeps the log in the account's folder and never recreates a deleted account")
    func fileStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "location-firings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = AccountDataFolder(url: root.appendingPathComponent("account", isDirectory: true))
        #expect(folder.locationReminderFirings.path.hasSuffix("account/LocationReminders/firings.json"))
        let store = FileLocationFiringStore(url: folder.locationReminderFirings)
        #expect(store.load() == LocationFiringLog(), "no file reads as an empty log")

        // Signed out: the account folder is gone, so nothing is written.
        store.save(LocationFiringLog(states: ["r": .inside]))
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))

        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let log = LocationFiringLog(lastFired: ["r": reminderNow], states: ["r": .inside])
        store.save(log)
        #expect(store.load() == log)
        #expect(FileLocationFiringStore(url: folder.locationReminderFirings).load() == log, "kept across launches")

        try Data("not json".utf8).write(to: folder.locationReminderFirings)
        #expect(store.load() == LocationFiringLog(), "a damaged file reads as an empty log")
    }

    @Test("The notification: discreet without titles, task and place with titles")
    func notification() {
        let region = WatchedRegion(
            reminderID: "r1", taskID: "t1", direction: .leave, center: point(), radiusMeters: 150,
            taskTitle: "Take the parcel", placeName: "Garage")
        let discreet = LocationNotificationRequest(region, firedAt: reminderNow, showsTitles: false)
        #expect(discreet.title == nil)
        #expect(discreet.placeName == nil)
        #expect(discreet.identifier == "opentodo.location.r1.1796724000000")
        #expect(LocationNotificationRequest.isLocationIdentifier(discreet.identifier))
        #expect(!ReminderNotificationRequest.isReminderIdentifier(discreet.identifier), "time reminders never touch it")

        let titled = LocationNotificationRequest(region, firedAt: reminderNow, showsTitles: true)
        #expect(titled.title == "Take the parcel")
        #expect(titled.placeName == "Garage")

        var encrypted = region
        encrypted.taskTitle = nil
        #expect(LocationNotificationRequest(encrypted, firedAt: reminderNow, showsTitles: true).placeName == nil)

        let target = LocationNotificationRequest.target(fromUserInfo: titled.userInfo)
        #expect(target?.reminderID == "r1")
        #expect(target?.taskID == "t1")
        #expect(ReminderNotificationRequest.taskID(fromUserInfo: titled.userInfo) == "t1", "a tap opens the task")
        #expect(titled.userInfo[LocationNotificationRequest.UserInfoKey.direction] == "leave")
        #expect(titled.userInfo.count == 3, "no position, no place, no title in the user info")
    }
}
