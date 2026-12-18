import Foundation
import OpenTodoModel

/// What a comment in a task's thread shows (issue #159): who wrote it, when, and its text
/// or a placeholder. Pure, so it is tested on Linux.
///
/// - **Author:** "You" for the signed-in account, the member's name when the caller knows
///   it, otherwise "Team member", each followed by the author's role in the task's project
///   when the caller knows it (issue #397); a guest's reply through a task page shows the name the
///   guest typed, marked "(guest)" (upstream docs/sync.md v1.15.0, "Comments": "A reply
///   through a task page is a comment by the page's publisher … with `guest_name`").
/// - **Time:** "Today, 14:02", "Yesterday, 9:15" or "Fri 13 Mar, 8:00" in the viewer's
///   calendar and time zone, with "edited" when the author changed it.
/// - **Text:** the Markdown body; "Comment deleted" in place of a deleted comment ("clients
///   show a 'comment deleted' placeholder in its place in the thread"); "Encrypted comment"
///   for a body this client cannot read, never the ciphertext.
public struct CommentPresentation: Hashable, Sendable {
    public var author: String
    /// The author's role in the task's project ("Owner", "Editor", …), shown and read
    /// after the name so that who wrote is clear without a picture (issue #397); `nil`
    /// when the caller knows none, and for a guest.
    public var role: String?
    /// `nil` for a deleted comment, and for one without a creation time.
    public var time: String?
    /// The Markdown body, or the placeholder.
    public var body: String
    /// `true` when ``body`` is a placeholder (deleted or encrypted), shown in secondary style.
    public var isPlaceholder: Bool
    /// The comment is the signed-in account's own.
    public var isOwn: Bool
    /// What VoiceOver reads: "Reply" for a reply, the author, their role, the time, then
    /// the text as stored. The row reads Markdown as plain text instead
    /// (``accessibilityLabel(readingBodyAs:)``).
    public var accessibilityLabel: String
    /// ``accessibilityLabel`` up to the text: reply, author, role and time.
    private var accessibilityPrefix: [String]

    /// - Parameters:
    ///   - comment: The comment.
    ///   - isReply: The comment is a reply in its thread.
    ///   - accountID: The signed-in account's server ID, `nil` when unknown.
    ///   - memberName: The author's name, when the caller knows the account's members.
    ///   - memberRole: The author's role in the task's project, in the viewer's language,
    ///     when the caller knows it.
    ///   - now: The current time, for "Today" and "Yesterday".
    ///   - calendar: The viewer's calendar and time zone.
    ///   - locale: The language and region.
    public init(
        _ comment: TaskComment, isReply: Bool = false, accountID: String?, memberName: String? = nil,
        memberRole: String? = nil, now: Date, calendar: Calendar, locale: Locale
    ) {
        let text = Localizer(locale: locale)
        isOwn = (accountID.map { !$0.isEmpty && $0 == comment.authorID } ?? false) && comment.guestName == nil
        let knownRole = memberRole?.trimmingCharacters(in: .whitespacesAndNewlines)
        role = comment.guestName == nil && knownRole?.isEmpty == false ? knownRole : nil
        if let guest = comment.guestName {
            author = text(.commentByGuest, guest)
        } else if isOwn {
            author = text(.commentByYou)
        } else if let memberName, !memberName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            author = memberName
        } else {
            author = text(.commentByMember)
        }
        if comment.isDeleted {
            body = text(.commentDeleted)
            isPlaceholder = true
            time = nil
        } else {
            if comment.isBodyEncrypted {
                body = text(.commentEncrypted)
                isPlaceholder = true
            } else {
                body = comment.body
                isPlaceholder = false
            }
            time = comment.createdAt.map { created in
                let when = Self.time(created, now: now, calendar: calendar, locale: locale)
                return comment.isEdited ? "\(when) · \(text(.commentEdited))" : when
            }
        }
        accessibilityPrefix = ([isReply ? text(.commentReply) : nil, author, role, time] as [String?])
            .compactMap { $0 }
        accessibilityLabel = (accessibilityPrefix + [body]).joined(separator: ", ")
    }

    /// ``accessibilityLabel`` with `spokenBody` in place of the text: the comment's Markdown
    /// as VoiceOver should read it, without its marks and link addresses (audit H-12).
    /// A placeholder is read as it is.
    public func accessibilityLabel(readingBodyAs spokenBody: String) -> String {
        guard !isPlaceholder else { return accessibilityLabel }
        return (accessibilityPrefix + [spokenBody]).joined(separator: ", ")
    }

    /// "Today, 14:02", "Yesterday, 9:15" or "Fri 13 Mar, 8:00" (with the year when it is
    /// not the current one), in `calendar`'s time zone.
    static func time(_ instant: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let text = Localizer(locale: locale)
        let parts = calendar.dateComponents([.hour, .minute], from: instant)
        let clock = DueFormatting.time(
            WallTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0), calendar: calendar, locale: locale)
        let day = CalendarDay(instant, in: calendar)
        let today = CalendarDay(now, in: calendar)
        if day == today { return text(.todayAtTime, clock) }
        if day == today.adding(days: -1) { return text(.yesterdayAtTime, clock) }
        let date = DueFormatting.date(day, today: today, calendar: calendar, locale: locale)
        return text(.dateAtTime, date, clock)
    }
}

/// The texts around a task's comment thread (issue #159): the heading, the empty state,
/// the field, and why writing is not possible. Pure, so it is tested on Linux.
public struct CommentThreadText: Hashable, Sendable {
    /// "Comments".
    public var heading: String
    /// "No comments yet".
    public var empty: String
    /// The field's placeholder, "Add a comment".
    public var placeholder: String
    /// The button that sends, "Send".
    public var send: String
    /// The action on one's own comment, "Delete Comment".
    public var delete: String
    /// Under the field when the text is over the server's limit.
    public var tooLong: String
    /// A comment of this device that the server has not confirmed yet.
    public var sending: String
    /// A comment of this device that could not be sent yet.
    public var notSent: String
    /// A comment the server refused.
    public var refused: String

    public init(locale: Locale) {
        let text = Localizer(locale: locale)
        heading = text(.comments)
        empty = text(.commentsEmpty)
        placeholder = text(.commentPlaceholder)
        send = text(.commentSend)
        delete = text(.commentDelete)
        tooLong = text(.commentTooLong)
        sending = text(.commentSending)
        notSent = text(.commentNotSent)
        refused = text(.commentRefused)
    }

    /// Why no comment can be written on a task here, or `nil` when one can.
    /// - Parameters:
    ///   - task: The task, `nil` while it is not found.
    ///   - accountID: The signed-in account's server ID, `nil` when unknown.
    public static func unavailableReason(task: TaskItem?, accountID: String?, locale: Locale) -> String? {
        let text = Localizer(locale: locale)
        guard let task, !task.isDeleted else { return nil }
        if task.isTitleEncrypted { return text(.commentsEncryptedTask) }
        if accountID?.isEmpty ?? true { return text(.commentsNeedAccount) }
        return nil
    }
}
