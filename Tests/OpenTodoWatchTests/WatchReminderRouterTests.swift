import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
import UserNotifications
@testable import OpenTodoWatch

// The iPhone's notifications in the Watch app (issues #27, #248, #263): what a tap or a button
// that watchOS hands to the Watch app does, and how a notification is shown while the app
// is in front. Reading the identifiers and user info is tested on Linux
// (WatchReminderResponseTests).

@Suite("Watch reminder router")
@MainActor
struct WatchReminderRouterTests {
    /// The response the delegate hands the router for a notification of the iPhone app.
    func response(
        _ identifier: String, action: String = "", tapped: Bool = true, userInfo: [AnyHashable: Any]
    ) -> WatchReminderResponse? {
        WatchReminderResponse(
            identifier: identifier, actionIdentifier: tapped ? UNNotificationDefaultActionIdentifier : action,
            isDefaultAction: tapped, userInfo: userInfo)
    }

    let followUpInfo: [AnyHashable: Any] = [
        "opentodo.taskID": "series", "opentodo.accountID": "a", "opentodo.followUpReason": "occurrence-moved",
    ]

    @Test("A tap or Open on a follow-up shows its task over Today, once, and completes nothing")
    func followUpOpensTheTask() throws {
        let router = WatchReminderRouter()
        var completed: [TaskID] = []
        router.start { completed.append($0) }

        router.handle(try #require(response("opentodo.followup.series", userInfo: followUpInfo)))
        #expect(router.pendingTaskID == "series")
        #expect(router.take() == "series")
        #expect(router.take() == nil)

        router.handle(
            try #require(
                response(
                    "opentodo.followup.series", action: WatchReminderResponse.openAction, tapped: false,
                    userInfo: followUpInfo)))
        #expect(router.take() == "series")

        // Dismissing it, or a Complete it never offers, reaches the router as nothing.
        #expect(response("opentodo.followup.series", action: "dismiss", tapped: false, userInfo: followUpInfo) == nil)
        #expect(
            response(
                "opentodo.followup.series", action: WatchReminderResponse.completeAction, tapped: false,
                userInfo: followUpInfo) == nil)
        #expect(completed.isEmpty)
    }

    @Test("A tap or Open on a location notification shows its task; Done and Dismiss complete nothing")
    func locationOpensTheTask() throws {
        let router = WatchReminderRouter()
        var completed: [TaskID] = []
        router.start { completed.append($0) }
        let id = "opentodo.location.arrive-water.1796724000000"
        let info: [AnyHashable: Any] = [
            "opentodo.taskID": "water", "opentodo.reminderID": "arrive-water", "opentodo.direction": "arrive",
        ]

        router.handle(try #require(response(id, userInfo: info)))
        #expect(router.take() == "water")
        #expect(router.take() == nil)
        router.handle(
            try #require(response(id, action: WatchReminderResponse.openAction, tapped: false, userInfo: info)))
        #expect(router.take() == "water")

        // Done and Dismiss run on the iPhone: on the Watch they reach the router as nothing.
        for action in ["opentodo.location.done", "opentodo.location.dismiss", WatchReminderResponse.completeAction] {
            #expect(response(id, action: action, tapped: false, userInfo: info) == nil)
        }
        #expect(completed.isEmpty)
        #expect(router.pendingTaskID == nil)
    }

    @Test("A tap on a reminder shows its task the same way; its Complete queues a completion")
    func reminderStillWorks() throws {
        let router = WatchReminderRouter()
        var completed: [TaskID] = []
        router.start { completed.append($0) }
        let info: [AnyHashable: Any] = ["opentodo.taskID": "t1"]

        router.handle(try #require(response("opentodo.reminder.r.1796724000000", userInfo: info)))
        #expect(router.take() == "t1")
        router.handle(
            try #require(
                response(
                    "opentodo.reminder.r.1796724000000", action: WatchReminderResponse.completeAction,
                    tapped: false, userInfo: info)))
        #expect(completed == ["t1"])
        #expect(router.pendingTaskID == nil)
    }

    @Test("In front, a reminder or location notification has its sound, a follow-up none, anything else is not shown")
    func presentation() {
        #expect(
            WatchReminderRouter.presentationOptions(forIdentifier: "opentodo.reminder.r.1796724000000")
                == [.banner, .list, .sound])
        #expect(WatchReminderRouter.presentationOptions(forIdentifier: "opentodo.followup.series") == [.banner, .list])
        #expect(
            WatchReminderRouter.presentationOptions(forIdentifier: "opentodo.location.r.1796724000000")
                == [.banner, .list, .sound])
        #expect(WatchReminderRouter.presentationOptions(forIdentifier: "other.1").isEmpty)
    }
}
