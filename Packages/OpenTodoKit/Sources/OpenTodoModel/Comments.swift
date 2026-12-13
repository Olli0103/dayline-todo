import Foundation

// Comments on a task (issue #159, part T7): read and write, viewers included.
//
// Upstream OpenTodo v1.15.0, docs/sync.md "Schema (v1)", entity `comment`:
// - `task_id`, `author_id`: "string (task id, account id; required, fixed at creation)"
// - `parent_id`: "string (comment id) or null"
// - `body`: "string (markdown, at most 64 KB like every value)"
// - `mentions`: "array of strings (account ids, and `group:<group id>` …; filtered at receipt)"
// - `reactions.<account id>`: "array of distinct reaction names, at most six …"
// - `created_at`: "number"; `edited_at`, `deleted_at`: "number or null"
// - `guest_name`: "string or null: the name a guest typed on a task page"
// docs/sync.md "Comments": "On the op that creates a comment, `author_id` must equal the
// submitting account …; `body`, `mentions`, `edited_at`, `parent_id` and `created_at` are
// accepted only from the author. `deleted_at` is accepted from the author, a project admin
// and the owner." "Viewers may comment." "Delete sets `deleted_at`; clients show a
// 'comment deleted' placeholder in its place in the thread." "Threads are derived from
// `parent_id`: a reply to a reply belongs to the same thread, a reply whose parent is
// unknown, on another task or part of a cycle starts its own thread."
//
// This client writes new top-level comments and deletes its own. Replies, editing,
// mentions and reactions are not written (owner decision 2026-12-10: mentions later);
// a reply that arrives is shown in its thread.

/// Phantom tag for ``CommentID``.
public enum CommentTag {}
/// Identifies a comment (the sync entity `comment`).
public typealias CommentID = Identifier<CommentTag>

/// One comment on a task, as the sync engine holds it.
public struct TaskComment: Hashable, Sendable, Codable, Identifiable {
    public var id: CommentID
    /// `task_id`, fixed at creation.
    public var taskID: TaskID
    /// `author_id`: the account that wrote it, fixed at creation. A guest's reply through a
    /// task page is the page publisher's (``guestName`` set).
    public var authorID: String
    /// `parent_id`: the comment this one replies to.
    public var parentID: CommentID?
    /// `body`, Markdown. An encrypted account's personal scope carries ciphertext
    /// (``isBodyEncrypted``).
    public var body: String
    public var createdAt: Date?
    public var editedAt: Date?
    public var deletedAt: Date?
    /// `guest_name`: the name a guest typed on a task page; `nil` for members' comments.
    public var guestName: String?

    public init(
        id: CommentID = .generate(), taskID: TaskID, authorID: String, parentID: CommentID? = nil, body: String,
        createdAt: Date? = nil, editedAt: Date? = nil, deletedAt: Date? = nil, guestName: String? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.authorID = authorID
        self.parentID = parentID
        self.body = body
        self.createdAt = createdAt
        self.editedAt = editedAt
        self.deletedAt = deletedAt
        self.guestName = guestName
    }

    /// Deleted: shown as "Comment deleted" in its thread.
    public var isDeleted: Bool { deletedAt != nil }

    /// Edited after it was written: marked "edited".
    public var isEdited: Bool { editedAt != nil }

    /// The body is end-to-end encrypted: show a placeholder, never the raw value.
    public var isBodyEncrypted: Bool { EncryptedValue.isEncrypted(body) }

    /// Whether `account` may delete this comment: it is not deleted and `account` wrote it.
    /// Upstream also lets a project admin and the owner delete any comment; this client
    /// does not know the role here, so it offers deleting only the user's own comments.
    public func canBeDeleted(by account: String?) -> Bool {
        guard let account, !account.isEmpty else { return false }
        return !isDeleted && authorID == account && guestName == nil
    }

    /// Creation time, then ID: the order of a thread (upstream web/src/lib/comments.ts
    /// v1.15.0, `byCreation`). A comment without `created_at` sorts first.
    public static func byCreation(_ a: TaskComment, _ b: TaskComment) -> Bool {
        let left = a.createdAt ?? .distantPast
        let right = b.createdAt ?? .distantPast
        return left != right ? left < right : a.id < b.id
    }
}

/// A top-level comment with every reply in its thread.
public struct CommentThread: Hashable, Sendable, Identifiable {
    public var root: TaskComment
    /// Replies at any depth, oldest first.
    public var replies: [TaskComment]

    public init(root: TaskComment, replies: [TaskComment] = []) {
        self.root = root
        self.replies = replies
    }

    public var id: CommentID { root.id }

    /// "A thread is shown unless every comment in it is deleted" (upstream
    /// web/src/lib/comments.ts v1.15.0, `threadVisible`).
    public var isVisible: Bool { !root.isDeleted || replies.contains { !$0.isDeleted } }

    /// Every comment of the thread in reading order.
    public var comments: [TaskComment] { [root] + replies }
}

/// The thread order of a task's comments (upstream docs/sync.md v1.15.0, "Comments",
/// "Threads"; the same order as upstream's `sync.ThreadOrder` and
/// web/src/lib/comments.ts `threadOrder`).
public enum CommentThreads {
    /// Top-level comments by creation time, each with every reply of its thread (a reply
    /// to a reply joins the same thread) by creation time. A comment whose parent is
    /// unknown, on another task, or part of a cycle starts its own thread. Deleted comments
    /// stay in place, so a placeholder can be shown; threads whose every comment is
    /// deleted are left out.
    public static func order(_ comments: [TaskComment]) -> [CommentThread] {
        var byID: [CommentID: TaskComment] = [:]
        for comment in comments { byID[comment.id] = comment }
        func root(of comment: TaskComment) -> CommentID {
            var seen: Set<CommentID> = [comment.id]
            var current = comment
            while true {
                guard let parentID = current.parentID, let parent = byID[parentID] else { return current.id }
                // A cycle: the comment starts its own thread.
                if seen.contains(parent.id) { return comment.id }
                if parent.taskID != comment.taskID { return current.id }
                seen.insert(parent.id)
                current = parent
            }
        }
        var threads: [CommentID: CommentThread] = [:]
        var replies: [(root: CommentID, comment: TaskComment)] = []
        for comment in comments {
            let rootID = root(of: comment)
            if rootID == comment.id {
                threads[comment.id] = CommentThread(root: comment)
            } else {
                replies.append((rootID, comment))
            }
        }
        for reply in replies { threads[reply.root]?.replies.append(reply.comment) }
        return threads.values
            .map { thread in
                var sorted = thread
                sorted.replies.sort(by: TaskComment.byCreation)
                return sorted
            }
            .sorted { TaskComment.byCreation($0.root, $1.root) }
            .filter(\.isVisible)
    }

    /// The number of comments that are not deleted (the count beside "Comments").
    public static func liveCount(_ comments: [TaskComment]) -> Int {
        comments.count(where: { !$0.isDeleted })
    }
}

/// The text of a new comment.
public enum CommentText {
    /// "64 KB per value counted as the JSON value's UTF-8 bytes" (upstream docs/sync.md
    /// v1.15.0, "Limits"). The JSON string's quotes and escapes count too, so the body is
    /// measured as encoded.
    public static let maximumBytes = 64 * 1024

    /// The body to send: the text without leading and trailing white space, or `nil` when
    /// nothing is left or it is too long (upstream web/src/lib/comments.ts: "a comment needs
    /// some text"; the text is trimmed).
    public static func body(from text: String) -> String? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isTooLong(body) else { return nil }
        return body
    }

    /// `true` when `text`, trimmed, is over the server's limit for one value.
    public static func isTooLong(_ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = (try? JSONEncoder().encode(body))?.count ?? body.utf8.count
        return encoded > maximumBytes
    }
}

extension TaskItem {
    /// Whether a comment can be written on this task here: it exists, is not deleted, and
    /// its title is not end-to-end encrypted. An encrypted title means the task is in an
    /// encrypted account's personal scope, whose comment `body` "carries ciphertext"
    /// (upstream docs/sync.md v1.15.0, "Encrypted values"), which this client cannot write.
    public var canBeCommented: Bool { !isDeleted && !isTitleEncrypted }
}

extension Command {
    // Comments (issue #159, T7). Each builder carries the whole comment, so the inverse is
    // exact.

    /// Writes a new top-level comment on `task` by `authorID` (the signed-in account's
    /// server ID: "`author_id` must equal the submitting account"), or `nil` when `text`
    /// has no words or is too long (``CommentText``).
    public static func addComment(
        to task: TaskItem, text: String, authorID: String, at now: Date, commentID: CommentID = .generate(),
        id: CommandID = .generate()
    ) -> Command? {
        guard let body = CommentText.body(from: text), !authorID.isEmpty else { return nil }
        return .addComment(
            id: id,
            comment: TaskComment(id: commentID, taskID: task.id, authorID: authorID, body: body, createdAt: now))
    }

    /// Deletes a comment (sets its tombstone). Its inverse restores it.
    public static func deleteComment(_ comment: TaskComment, id: CommandID = .generate()) -> Command {
        .deleteComment(id: id, comment: comment)
    }

    /// The comment this command changes, or `nil` for any other command.
    public var commentID: CommentID? {
        switch self {
        case let .addComment(_, comment), let .deleteComment(_, comment): comment.id
        default: nil
        }
    }

    /// Applies a comment command to the current local state of its comment.
    ///
    /// - Parameters:
    ///   - current: the comment as stored now (possibly a tombstone), or `nil`.
    ///   - now: the time recorded as `deletedAt` by a deletion.
    /// - Returns: the new state of the comment; `nil` for any other command.
    /// - Throws: ``CommandError/commentNotFound(_:)`` or
    ///   ``CommandError/commentAlreadyExists(_:)``.
    public func applyToComment(_ current: TaskComment?, at now: Date) throws(CommandError) -> TaskComment? {
        switch self {
        case let .addComment(_, comment):
            if let current {
                guard current.isDeleted, current.taskID == comment.taskID else {
                    throw .commentAlreadyExists(comment.id)
                }
                // Restore (the undo of a deletion): the stored values stay; only the
                // tombstone goes.
                var restored = current
                restored.deletedAt = nil
                return restored
            }
            var created = comment
            created.deletedAt = nil
            return created
        case let .deleteComment(_, removed):
            guard var comment = current, !comment.isDeleted, comment.taskID == removed.taskID else {
                throw .commentNotFound(removed.id)
            }
            comment.deletedAt = now
            return comment
        default:
            return nil
        }
    }
}
