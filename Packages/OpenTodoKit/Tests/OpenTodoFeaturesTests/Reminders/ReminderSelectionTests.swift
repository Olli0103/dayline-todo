import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Which reminders become local notifications (issue #156; upstream docs/sync.md v1.16.0
/// "Reminders", docs/reminders.md "Trash and archived projects").
@Suite("Reminder selection")
struct ReminderSelectionTests {
    private func select(_ snapshot: ReminderSnapshot, limit: Int = ReminderSelection.limit) -> [String] {
        ReminderSelection.select(snapshot, now: reminderNow, limit: limit).map(\.reminderID.rawValue)
    }

    @Test("Only reminders that fire after now and within the next seven days")
    func window() {
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [
                timeReminder("past", task: "t", fireAt: reminderNow.adding(minutes: -1)),
                timeReminder("now", task: "t", fireAt: reminderNow),
                timeReminder("soon", task: "t", fireAt: reminderNow.adding(minutes: 1)),
                timeReminder("edge", task: "t", fireAt: reminderNow.adding(days: 7)),
                timeReminder("later", task: "t", fireAt: reminderNow.adding(days: 7).adding(minutes: 1)),
            ])
        #expect(select(snapshot) == ["soon", "edge"])
    }

    @Test("Nearest first, then by reminder ID; at most 64")
    func orderAndLimit() {
        let reminders = (0..<100).map { index in
            timeReminder(
                String(format: "r%03d", index), task: "t", fireAt: reminderNow.adding(minutes: Double(100 - index)))
        }
        let selected = ReminderSelection.select(
            ReminderSnapshot(tasks: [reminderTask("t")], reminders: reminders), now: reminderNow)
        #expect(selected.count == 64)
        #expect(selected.first?.reminderID == "r099")
        #expect(selected.last?.reminderID == "r036")
        #expect(selected.map(\.fireAt) == selected.map(\.fireAt).sorted())

        let tie = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [
                timeReminder("b", task: "t", fireAt: reminderNow.adding(minutes: 5)),
                timeReminder("a", task: "t", fireAt: reminderNow.adding(minutes: 5)),
            ])
        #expect(select(tie) == ["a", "b"])
        #expect(select(tie, limit: 1) == ["a"])
        #expect(select(tie, limit: 0).isEmpty)
    }

    @Test("Relative, absolute and deadline reminders fire at their stored fire_at")
    func timeKinds() {
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [
                timeReminder("rel", task: "t", kind: .relative, fireAt: reminderNow.adding(minutes: 30), offset: -30),
                timeReminder("abs", task: "t", kind: .absolute, fireAt: reminderNow.adding(minutes: 40)),
                timeReminder("dl", task: "t", kind: .deadline, fireAt: reminderNow.adding(minutes: 50), offset: -1_440),
            ])
        #expect(select(snapshot) == ["rel", "abs", "dl"])
    }

    @Test("A relative or deadline reminder without fire_at (no due date, no deadline) does not fire")
    func relativeWithoutDue() {
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [
                timeReminder("rel", task: "t", kind: .relative, fireAt: nil, offset: -30),
                timeReminder("dl", task: "t", kind: .deadline, fireAt: nil, offset: 0),
            ])
        #expect(select(snapshot).isEmpty)
    }

    @Test("Location reminders, unknown kinds and reminders without a kind are left out")
    func otherKinds() {
        let fire = reminderNow.adding(minutes: 10)
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [
                timeReminder("arrive", task: "t", kind: .arrive, fireAt: fire),
                timeReminder("leave", task: "t", kind: .leave, fireAt: fire),
                timeReminder("new", task: "t", kind: .other("sunrise"), fireAt: fire),
                timeReminder("none", task: "t", kind: nil, fireAt: fire),
            ])
        #expect(select(snapshot).isEmpty)
    }

    @Test("Completed, deleted and unknown tasks never fire")
    func taskState() {
        let fire = reminderNow.adding(minutes: 10)
        let snapshot = ReminderSnapshot(
            tasks: [
                reminderTask("open"), reminderTask("done", completed: true), reminderTask("gone", deleted: true),
            ],
            reminders: [
                timeReminder("a", task: "open", fireAt: fire),
                timeReminder("b", task: "done", fireAt: fire),
                timeReminder("c", task: "gone", fireAt: fire),
                timeReminder("d", task: "missing", fireAt: fire),
            ])
        #expect(select(snapshot) == ["a"])
    }

    @Test("A deleted reminder never fires")
    func deletedReminder() {
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: 10), deleted: true)])
        #expect(select(snapshot).isEmpty)
    }

    @Test("A dismissal counts only for the current firing; an older one belongs to an earlier firing")
    func dismissedAndSnoozed() {
        let fire = reminderNow.adding(minutes: 10)
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [
                // Dismissed at or after its firing time: this firing is over.
                timeReminder("dismissed", task: "t", fireAt: fire, dismissedAt: fire),
                timeReminder("dismissedLater", task: "t", fireAt: fire, dismissedAt: fire.adding(minutes: 1)),
                // Snoozed after an earlier dismissal: the new fire_at is later than dismissed_at.
                timeReminder(
                    "snoozed", task: "t", fireAt: fire.adding(minutes: 10),
                    dismissedAt: reminderNow.adding(minutes: -3)),
            ])
        #expect(select(snapshot) == ["snoozed"])
    }

    @Test("delivered_at (written by the server's push) does not stop a local notification")
    func delivered() {
        let fire = reminderNow.adding(minutes: 10)
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [timeReminder("r", task: "t", fireAt: fire, deliveredAt: reminderNow.adding(minutes: -60))])
        #expect(select(snapshot) == ["r"])
    }

    @Test("A task whose project, or a project above it, is in the Trash or unknown does not fire")
    func projects() {
        let fire = reminderNow.adding(minutes: 10)
        let parent = Project(id: "parent", name: "Parent")
        let child = Project(id: "child", name: "Child", parentID: "parent")
        let orphan = Project(id: "orphan", name: "Orphan", parentID: "trashed")
        let cycleA = Project(id: "cycleA", name: "A", parentID: "cycleB")
        let cycleB = Project(id: "cycleB", name: "B", parentID: "cycleA")
        let snapshot = ReminderSnapshot(
            tasks: [
                reminderTask("inbox"), reminderTask("inChild", projectID: "child"),
                reminderTask("inOrphan", projectID: "orphan"), reminderTask("inTrashed", projectID: "trashed"),
                reminderTask("inCycle", projectID: "cycleA"),
            ],
            reminders: ["inbox", "inChild", "inOrphan", "inTrashed", "inCycle"].map {
                timeReminder("r-\($0)", task: $0, fireAt: fire)
            },
            projects: [parent, child, orphan, cycleA, cycleB])
        #expect(Set(select(snapshot)) == ["r-inbox", "r-inChild", "r-inCycle"])
    }

    @Test("A task whose project, or a project above it, is archived does not fire; restored, it does")
    func archivedProjects() {
        // Upstream docs/reminders.md, "Trash and archived projects" (issue #418).
        let fire = reminderNow.adding(minutes: 10)
        let trip = Project(id: "trip", name: "Trip", isArchived: true)
        // Restored on its own while its parent stays archived.
        let photos = Project(id: "photos", name: "Photos", parentID: "trip")
        let home = Project(id: "home", name: "Home")
        let tasks = [
            reminderTask("inTrip", projectID: "trip"), reminderTask("inPhotos", projectID: "photos"),
            reminderTask("inHome", projectID: "home"),
        ]
        let reminders = ["inTrip", "inPhotos", "inHome"].map { timeReminder("r-\($0)", task: $0, fireAt: fire) }
        let archived = ReminderSnapshot(tasks: tasks, reminders: reminders, projects: [trip, photos, home])
        #expect(select(archived) == ["r-inHome"])

        var restored = trip
        restored.isArchived = false
        let back = ReminderSnapshot(tasks: tasks, reminders: reminders, projects: [restored, photos, home])
        #expect(Set(select(back)) == ["r-inTrip", "r-inPhotos", "r-inHome"])
    }

    @Test("An encrypted title is never put into a notification")
    func encryptedTitle() {
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("plain", title: "Call Alex"), reminderTask("sealed", title: "enc:v1:abc")],
            reminders: [
                timeReminder("a", task: "plain", fireAt: reminderNow.adding(minutes: 1)),
                timeReminder("b", task: "sealed", fireAt: reminderNow.adding(minutes: 2)),
            ])
        let selected = ReminderSelection.select(snapshot, now: reminderNow)
        #expect(selected.map(\.taskTitle) == ["Call Alex", nil])
    }

    @Test("A reminder listed twice is scheduled once")
    func duplicates() {
        let reminder = timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: 1))
        #expect(select(ReminderSnapshot(tasks: [reminderTask("t")], reminders: [reminder, reminder])) == ["r"])
    }
}
