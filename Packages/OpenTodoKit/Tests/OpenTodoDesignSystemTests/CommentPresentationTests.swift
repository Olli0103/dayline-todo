import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// What a comment in a task's thread shows (issue #159), against the fixed reference date:
/// Wednesday 11 March 2026, 11:00 in Berlin. Account IDs are invented.
@Suite("CommentPresentation")
struct CommentPresentationTests {
    static let now = Fixtures.referenceDate
    static let berlin = Fixtures.referenceCalendar
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")
    static let me = "account-me"

    static func comment(
        author: String = "account-other", body: String = "Looks **good**", minutesAgo: Double = 30,
        edited: Bool = false, deleted: Bool = false, guest: String? = nil
    ) -> TaskComment {
        let created = now.addingTimeInterval(-minutesAgo * 60)
        return TaskComment(
            id: "c1", taskID: "t1", authorID: author, body: body, createdAt: created,
            editedAt: edited ? created.addingTimeInterval(60) : nil, deletedAt: deleted ? now : nil, guestName: guest)
    }

    static func present(
        _ comment: TaskComment, _ locale: Locale = english, isReply: Bool = false, memberName: String? = nil,
        accountID: String? = me
    ) -> CommentPresentation {
        CommentPresentation(
            comment, isReply: isReply, accountID: accountID, memberName: memberName, now: now, calendar: berlin,
            locale: locale)
    }

    @Test("The author: you, a named member, a team member, or a guest")
    func author() {
        let own = Self.present(Self.comment(author: Self.me))
        #expect(own.author == "You")
        #expect(own.isOwn)
        #expect(Self.present(Self.comment(author: Self.me), Self.german).author == "Du")
        let other = Self.present(Self.comment())
        #expect(other.author == "Team member")
        #expect(!other.isOwn)
        #expect(Self.present(Self.comment(), Self.german).author == "Teammitglied")
        #expect(Self.present(Self.comment(), memberName: "Member A").author == "Member A")
        #expect(Self.present(Self.comment(), memberName: "  ").author == "Team member")
        // A guest's reply is the page publisher's, so it is never "You".
        let guest = Self.present(Self.comment(author: Self.me, guest: "Guest A"))
        #expect(guest.author == "Guest A (guest)")
        #expect(!guest.isOwn)
        #expect(Self.present(Self.comment(guest: "Guest A"), Self.german).author == "Guest A (Gast)")
        // Without a known account nothing is one's own.
        #expect(!Self.present(Self.comment(author: Self.me), accountID: nil).isOwn)
        #expect(!Self.present(Self.comment(author: ""), accountID: "").isOwn)
    }

    @Test("The time: today, yesterday or the date, and whether it was edited")
    func time() {
        let today = Self.present(Self.comment(minutesAgo: 60))
        #expect(today.time?.hasPrefix("Today, ") == true)
        #expect(today.time?.contains("10:00") == true)
        #expect(Self.present(Self.comment(minutesAgo: 60), Self.german).time?.hasPrefix("Heute, ") == true)
        let yesterday = Self.present(Self.comment(minutesAgo: 24 * 60))
        #expect(yesterday.time?.hasPrefix("Yesterday, ") == true)
        let earlier = Self.present(Self.comment(minutesAgo: 5 * 24 * 60)).time ?? ""
        // 6 March 2026, a Friday.
        #expect(earlier.contains("6") && earlier.contains("Mar") && earlier.contains("11:00"))
        let edited = Self.present(Self.comment(edited: true)).time ?? ""
        #expect(edited.hasSuffix(" · edited"))
        #expect(Self.present(Self.comment(edited: true), Self.german).time?.hasSuffix(" · bearbeitet") == true)
        var undated = Self.comment()
        undated.createdAt = nil
        #expect(Self.present(undated).time == nil)
    }

    @Test("The text: the body, or a placeholder for a deleted or encrypted comment")
    func body() {
        let live = Self.present(Self.comment())
        #expect(live.body == "Looks **good**")
        #expect(!live.isPlaceholder)
        let deleted = Self.present(Self.comment(edited: true, deleted: true))
        #expect(deleted.body == "Comment deleted")
        #expect(deleted.isPlaceholder)
        #expect(deleted.time == nil)
        #expect(Self.present(Self.comment(deleted: true), Self.german).body == "Kommentar gelöscht")
        let encrypted = Self.present(Self.comment(body: "enc:v1:Ym9keQ"))
        #expect(encrypted.body == "Encrypted comment")
        #expect(encrypted.isPlaceholder)
        #expect(!encrypted.accessibilityLabel.contains("enc:"))
    }

    @Test("VoiceOver reads reply, author, time and text")
    func accessibility() {
        let reply = Self.present(Self.comment(minutesAgo: 60), isReply: true)
        #expect(reply.accessibilityLabel.hasPrefix("Reply, Team member, Today, "))
        #expect(reply.accessibilityLabel.hasSuffix(", Looks **good**"))
        let deleted = Self.present(Self.comment(deleted: true))
        #expect(deleted.accessibilityLabel == "Team member, Comment deleted")
    }

    @Test("The thread's texts in English and German")
    func threadText() {
        let english = CommentThreadText(locale: Self.english)
        #expect(english.heading == "Comments")
        #expect(english.empty == "No comments yet")
        #expect(english.placeholder == "Add a comment")
        #expect(english.send == "Send")
        let german = CommentThreadText(locale: Self.german)
        #expect(german.heading == "Kommentare")
        #expect(german.placeholder == "Kommentar hinzufügen")
        #expect(german.delete == "Kommentar löschen")
    }

    @Test("Why no comment can be written")
    func unavailable() {
        let task = TaskItem(id: "t1", title: "Plan", createdAt: Self.now)
        #expect(CommentThreadText.unavailableReason(task: task, accountID: Self.me, locale: Self.english) == nil)
        #expect(CommentThreadText.unavailableReason(task: nil, accountID: Self.me, locale: Self.english) == nil)
        #expect(
            CommentThreadText.unavailableReason(task: task, accountID: nil, locale: Self.english)
                == "Sign in again to write comments.")
        var encrypted = task
        encrypted.title = "enc:v1:dGl0bGU"
        #expect(
            CommentThreadText.unavailableReason(task: encrypted, accountID: Self.me, locale: Self.german)
                == "Bei einer verschlüsselten Aufgabe kannst du hier keine Kommentare schreiben.")
    }

    @Test("The author's role is shown and read after the name; a guest has none (issue #397)")
    func role() {
        let named = CommentPresentation(
            Self.comment(), accountID: Self.me, memberName: "Alex", memberRole: "Owner", now: Self.now,
            calendar: Self.berlin, locale: Self.english)
        #expect(named.author == "Alex")
        #expect(named.role == "Owner")
        #expect(named.accessibilityLabel.hasPrefix("Alex, Owner, Today, "))
        let own = CommentPresentation(
            Self.comment(author: Self.me), accountID: Self.me, memberRole: "Editor", now: Self.now,
            calendar: Self.berlin, locale: Self.english)
        #expect(own.author == "You")
        #expect(own.role == "Editor")
        let guest = CommentPresentation(
            Self.comment(guest: "Guest A"), accountID: Self.me, memberRole: "Editor", now: Self.now,
            calendar: Self.berlin, locale: Self.english)
        #expect(guest.role == nil)
        #expect(!guest.accessibilityLabel.contains("Editor"))
        let unknown = CommentPresentation(
            Self.comment(), accountID: Self.me, memberName: "Alex", memberRole: "  ", now: Self.now,
            calendar: Self.berlin, locale: Self.english)
        #expect(unknown.role == nil)
        #expect(Self.present(Self.comment()).role == nil)
    }
}

@Suite("AvatarPresentation: the initial that stands in for a picture (issue #397)")
struct AvatarPresentationTests {
    @Test("The first letter or digit, in capitals")
    func initial() {
        #expect(AvatarPresentation.initial(of: "olli") == "O")
        #expect(AvatarPresentation.initial(of: "  alex Example") == "A")
        #expect(AvatarPresentation.initial(of: "Élodie") == "É")
        #expect(AvatarPresentation.initial(of: "ßeta") == "ß")
        #expect(AvatarPresentation.initial(of: "(Sam)") == "S")
        #expect(AvatarPresentation.initial(of: "7 of 9") == "7")
    }

    @Test("No name, an empty one or one without letters has no initial")
    func none() {
        #expect(AvatarPresentation.initial(of: nil) == nil)
        #expect(AvatarPresentation.initial(of: "") == nil)
        #expect(AvatarPresentation.initial(of: "   ") == nil)
        #expect(AvatarPresentation.initial(of: "…!") == nil)
    }
}

@Suite("TaskRowPresentation: the assignee for VoiceOver (issue #397)")
struct TaskRowAssigneeAccessibilityTests {
    private func row(assigneeName: String? = nil, isAssignedToUser: Bool = false, locale: String = "en_US")
        -> TaskRowPresentation
    {
        TaskRowPresentation(
            task: TaskItem(id: "t1", title: "Order paint", createdAt: Date(timeIntervalSince1970: 1_799_000_000)),
            projectName: "Renovation",
            now: Date(timeIntervalSince1970: 1_800_000_000), calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: locale), assigneeName: assigneeName, isAssignedToUser: isAssignedToUser)
    }

    @Test("A task assigned to the user reads Assigned to you, in English and German")
    func assignedToUser() {
        #expect(row(isAssignedToUser: true).accessibilityLabel.contains("Assigned to you"))
        #expect(row(isAssignedToUser: true, locale: "de_DE").accessibilityLabel.contains("Dir zugewiesen"))
        #expect(row(isAssignedToUser: true).assigneeName == nil, "No name in the metadata line")
    }

    @Test("Another assignee is named; an unassigned task says nothing")
    func others() {
        let named = row(assigneeName: "Alex").accessibilityLabel
        #expect(named.contains("Assigned to Alex") && !named.contains("Assigned to you"))
        #expect(!row().accessibilityLabel.contains("Assigned"))
    }
}
