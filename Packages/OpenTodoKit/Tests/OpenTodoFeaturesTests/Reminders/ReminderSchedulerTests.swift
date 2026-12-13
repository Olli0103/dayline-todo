import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

@Suite("Reminder notifications and scheduler")
struct ReminderSchedulerTests {
    private func request(_ id: String, minutes: Double, title: String? = nil) -> ReminderNotificationRequest {
        ReminderNotificationRequest(
            reminderID: ReminderID(id), taskID: "t", fireAt: reminderNow.adding(minutes: minutes), title: title)
    }

    @Test("The identifier names the reminder and its firing time")
    func identifier() {
        let request = request("r1", minutes: 0)
        #expect(request.identifier == "opentodo.reminder.r1.1796724000000")
        #expect(ReminderNotificationRequest.isReminderIdentifier(request.identifier))
        #expect(!ReminderNotificationRequest.isReminderIdentifier("other.r1"))
        // A snoozed reminder (new fire_at) is another notification.
        #expect(self.request("r1", minutes: 10).identifier != request.identifier)
    }

    @Test("User info round-trips, with and without a title")
    func userInfo() {
        for original in [request("r1", minutes: 5, title: "Call Alex"), request("r2", minutes: 6)] {
            let info = original.userInfo as [AnyHashable: Any]
            #expect(ReminderNotificationRequest(userInfo: info) == original)
            #expect(ReminderNotificationRequest.taskID(fromUserInfo: info) == "t")
        }
        #expect(ReminderNotificationRequest(userInfo: ["something": "else"]) == nil)
    }

    @Test("Discreet by default: the title only when titles are shown")
    func discreet() {
        let due = DueReminder(reminderID: "r", taskID: "t", fireAt: reminderNow, taskTitle: "Call Alex")
        #expect(ReminderNotificationRequest(due, showsTitles: false).title == nil)
        #expect(ReminderNotificationRequest(due, showsTitles: true).title == "Call Alex")
        var sealed = due
        sealed.taskTitle = nil
        #expect(ReminderNotificationRequest(sealed, showsTitles: true).title == nil)
    }

    @Test("The plan keeps unchanged notifications, removes stale and unreadable ones, adds new and changed ones")
    func plan() {
        let keep = request("keep", minutes: 1)
        let changedOld = request("changed", minutes: 2)
        let changedNew = request("changed", minutes: 2, title: "Now with title")
        let stale = request("stale", minutes: 3)
        let new = request("new", minutes: 4)
        let pending = [
            PendingReminderNotification(keep), PendingReminderNotification(changedOld),
            PendingReminderNotification(stale),
            PendingReminderNotification(identifier: "opentodo.reminder.broken", request: nil),
        ]
        let plan = ReminderSchedulePlan.diff(pending: pending, wanted: [keep, changedNew, new])
        #expect(plan.remove == ["opentodo.reminder.broken", stale.identifier])
        #expect(plan.add == [changedNew, new])
        #expect(ReminderSchedulePlan.diff(pending: [PendingReminderNotification(keep)], wanted: [keep]).isEmpty)
    }

    @Test("Rescheduling makes the pending notifications equal to the selection")
    func reschedule() async {
        let center = FakeNotificationCenter()
        let scheduler = ReminderScheduler(center: center, now: { reminderNow })
        var snapshot = ReminderSnapshot(
            tasks: [reminderTask("t", title: "Call Alex")],
            reminders: [
                timeReminder("a", task: "t", fireAt: reminderNow.adding(minutes: 10)),
                timeReminder("b", task: "t", fireAt: reminderNow.adding(minutes: 20)),
            ])
        await scheduler.reschedule(snapshot, showsTitles: false)
        #expect(center.pendingRequests.map(\.reminderID) == ["a", "b"])
        #expect(center.pendingRequests.allSatisfy { $0.title == nil })

        // Snooze "a" (new fire_at), delete "b": one removed and one replaced.
        snapshot.reminders = [timeReminder("a", task: "t", fireAt: reminderNow.adding(minutes: 30))]
        let plan = await scheduler.reschedule(snapshot, showsTitles: false)
        #expect(plan.remove.count == 2)
        #expect(center.pendingRequests.map(\.fireAt) == [reminderNow.adding(minutes: 30)])

        // Titles on: the same notification with the title.
        await scheduler.reschedule(snapshot, showsTitles: true)
        #expect(center.pendingRequests.map(\.title) == ["Call Alex"])

        // Nothing changed: nothing is removed or added.
        let unchanged = await scheduler.reschedule(snapshot, showsTitles: true)
        #expect(unchanged.isEmpty)
    }

    @Test("At most 64 pending notifications, the nearest ones")
    func limit() async {
        let center = FakeNotificationCenter()
        let scheduler = ReminderScheduler(center: center, now: { reminderNow })
        let reminders = (1...80).map {
            timeReminder("r\($0)", task: "t", fireAt: reminderNow.adding(minutes: Double($0)))
        }
        let snapshot = ReminderSnapshot(tasks: [reminderTask("t")], reminders: reminders)
        await scheduler.reschedule(snapshot, showsTitles: false)
        #expect(center.pendingRequests.count == 64)
        #expect(center.pendingRequests.last?.reminderID == "r64")
    }

    @Test("Removing all clears pending and delivered reminder notifications")
    func removeAll() async {
        let center = FakeNotificationCenter()
        center.setPending([PendingReminderNotification(request("a", minutes: 1))])
        center.deliver("opentodo.reminder.old.1")
        await ReminderScheduler(center: center).removeAll()
        #expect(center.pendingRequests.isEmpty)
        #expect(center.delivered.isEmpty)
    }
}
