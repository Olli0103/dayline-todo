import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing
import UserNotifications
@testable import OpenTodo

/// Shared-task notifications follow Show task titles like reminders do (December 2026
/// audit, rest of WP-08): with it off, the lock screen says "A shared task" and leaves out
/// both the title and a comment's first words. Who made the change still shows. Invented
/// names and titles only.
@Suite("Shared-task notifications and Show task titles")
@MainActor
struct TeamNotificationTitleTests {
    private static let comment = TeamNotificationRequest(
        kind: .commented, taskID: TaskID("invented-task"), title: "Plan the offsite",
        excerpt: "Booked the room", at: Date(timeIntervalSince1970: 1_800_000_000), actorName: "Ben")
    private static let sharedTask = String(localized: "A shared task", table: "TeamNotifications")

    @Test(arguments: [TeamNotificationKind.assigned, .completed, .reopened, .commented])
    func titlesOffHideTheTask(kind: TeamNotificationKind) {
        var request = Self.comment
        request.kind = kind
        let content = UserNotificationTeamPoster.content(request, showsTitles: false)
        #expect(content.body == Self.sharedTask)
        #expect(!content.body.contains("Plan the offsite"))
        #expect(!content.body.contains("Booked the room"))
        #expect(content.title == UserNotificationTeamPoster.title(request))
        #expect(content.title.contains("Ben"))
    }

    @Test func titlesOnShowTheTaskAndComment() {
        let content = UserNotificationTeamPoster.content(Self.comment, showsTitles: true)
        #expect(content.body.contains("Plan the offsite"))
        #expect(content.body.contains("Booked the room"))
    }

    /// The tap still opens the task: only the visible text changes.
    @Test func titlesOffKeepTheTap() {
        let hidden = UserNotificationTeamPoster.content(Self.comment, showsTitles: false)
        let shown = UserNotificationTeamPoster.content(Self.comment, showsTitles: true)
        #expect(NSDictionary(dictionary: hidden.userInfo).isEqual(to: shown.userInfo))
        #expect(hidden.threadIdentifier == shown.threadIdentifier)
    }
}
