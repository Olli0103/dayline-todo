import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

@Suite("Reminder notifications on the Watch")
@MainActor
struct WatchReminderResponseTests {
    let clock = TestClock()

    private let info: [AnyHashable: Any] = ["opentodo.taskID": "t1", "opentodo.reminderID": "r"]

    @Test("A tap or Open shows the task; Complete completes it; anything else is ignored")
    func parsing() {
        let id = "opentodo.reminder.r.1796724000000"
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == .open("t1"))
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.openAction, isDefaultAction: false,
                userInfo: info) == .open("t1"))
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.completeAction, isDefaultAction: false,
                userInfo: info)?.taskID == "t1")
        // Dismissed, another app's notification, or no task.
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "dismiss", isDefaultAction: false, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: "other.1", actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: [:]) == nil)
    }

    @Test("A tap or Open on a follow-up shows its task; nothing else does (issue #248)")
    func followUp() {
        let id = "opentodo.followup.t1"
        let info: [AnyHashable: Any] = [
            "opentodo.taskID": "t1", "opentodo.accountID": "a", "opentodo.followUpReason": "needs-connection",
        ]
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == .open("t1"))
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.openAction, isDefaultAction: false,
                userInfo: info) == .open("t1"))
        // A follow-up has no Complete: even a Complete action never completes from it.
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.completeAction, isDefaultAction: false,
                userInfo: info) == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "dismiss", isDefaultAction: false, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: [:]) == nil)
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: ["opentodo.taskID": ""])
                == nil)
    }

    @Test("A tap or Open on a location notification shows its task; Done and Dismiss are never read (issue #263)")
    func location() {
        let id = "opentodo.location.r.1796724000000"
        let info: [AnyHashable: Any] = [
            "opentodo.taskID": "t1", "opentodo.reminderID": "r", "opentodo.direction": "arrive",
            "opentodo.occurrence": "2026-12-09",
        ]
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == .open("t1"))
        // Open of the category without Done.
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.openAction, isDefaultAction: false,
                userInfo: info) == .open("t1"))
        // Done and Dismiss are background actions, which run on the iPhone; on the Watch
        // they are nothing, and so is a Complete the notification never offers.
        for action in ["opentodo.location.done", "opentodo.location.dismiss", WatchReminderResponse.completeAction] {
            #expect(
                WatchReminderResponse(identifier: id, actionIdentifier: action, isDefaultAction: false, userInfo: info)
                    == nil)
        }
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "dismiss", isDefaultAction: false, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: [:]) == nil)
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: ["opentodo.taskID": ""])
                == nil)
    }

    @Test("The Watch reads reminders, follow-ups and location notifications; a follow-up alone plays no sound")
    func kinds() {
        #expect(WatchReminderResponse.Kind(identifier: "opentodo.reminder.r.1796724000000") == .reminder)
        #expect(WatchReminderResponse.Kind(identifier: "opentodo.followup.t1") == .followUp)
        #expect(WatchReminderResponse.Kind(identifier: "opentodo.location.r.1796724000000") == .location)
        #expect(WatchReminderResponse.Kind(identifier: "other.1") == nil)
        #expect(WatchReminderResponse.Kind.reminder.playsSound)
        #expect(!WatchReminderResponse.Kind.followUp.playsSound)
        #expect(WatchReminderResponse.Kind.location.playsSound)
    }

    @Test("Complete from a notification queues a change only for a task the Watch shows open")
    func completeFromReminder() {
        let store = WatchTodayStore(
            outbox: .inMemory(now: clock.closure), snapshotStorage: InMemoryWatchBridgeStorage(),
            calendar: Times.calendar, now: clock.closure)
        // Before the first snapshot nothing is known.
        #expect(!store.completeFromReminder(Tasks.today.id))
        store.receive(.snapshot(TodaySnapshot(
            generatedAt: Times.now, buckets: Tasks.buckets, accountKey: fixtureAccountKey)))
        // Not in the iPhone's Today (another account's, or not due today): nothing.
        #expect(!store.completeFromReminder("unknown"))
        #expect(store.completeFromReminder(Tasks.today.id))
        #expect(store.queue.changes.map(\.state) == [.savedOnWatch])
        // Completed already: not queued twice.
        #expect(!store.completeFromReminder(Tasks.today.id))
        #expect(store.queue.changes.count == 1)
    }
}
