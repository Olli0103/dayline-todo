import Foundation
import OpenTodoModel

// Comments from the synced registers (issue #159, T7). Shared by the store's migration v12
// (back-fill) and the sync engine's row materializer, so both derive the same rows.

/// The comment fields this client reads and writes (upstream docs/sync.md v1.15.0,
/// "Schema (v1)", `comment`). `mentions`, the `reactions.<account id>` family and `page_id`
/// are kept as registers only: nothing here shows or writes them.
package enum CommentField: String, CaseIterable, Hashable, Sendable {
    /// "string (task id …; required, fixed at creation)".
    case taskID = "task_id"
    /// "string (… account id; required, fixed at creation)".
    case authorID = "author_id"
    case parentID = "parent_id"
    case body
    /// Written with a new comment (`[]`), never read.
    case mentions
    case createdAt = "created_at"
    case editedAt = "edited_at"
    case deletedAt = "deleted_at"
    case guestName = "guest_name"

    /// The fields that make up the row (every field but ``mentions``).
    package static let modelled: [CommentField] = allCases.filter { $0 != .mentions }
}

extension SyncedRows {
    /// The comment row, or `nil` when nothing modelled is known, or its task or author is
    /// not known yet (`task_id` and `author_id` are "required, fixed at creation", so a row
    /// never exists without them). `skipped` lists fields whose winning value did not
    /// decode; the row keeps its previous value of those.
    package static func comment(
        _ id: CommentID, current: TaskComment?, winners: [String: FieldRegister]
    ) -> (row: TaskComment?, skipped: [String]) {
        let modelled = CommentField.modelled.filter { winners[$0.rawValue] != nil }
        guard current != nil || !modelled.isEmpty else { return (nil, []) }
        var row = current ?? TaskComment(id: id, taskID: TaskID(""), authorID: "", body: "")
        var knownTask = current != nil
        var knownAuthor = current != nil
        var skipped: [String] = []
        for field in modelled {
            guard let value = winners[field.rawValue]?.value else { continue }
            let name = "comment." + field.rawValue
            do {
                switch field {
                case .taskID:
                    row.taskID = TaskID(try commentDecode(String.self, value, field: name))
                    knownTask = true
                case .authorID:
                    row.authorID = try commentDecode(String.self, value, field: name)
                    knownAuthor = true
                case .parentID:
                    row.parentID = try commentDecode(String?.self, value, field: name).map(CommentID.init(rawValue:))
                case .body: row.body = try commentDecode(String?.self, value, field: name) ?? ""
                case .createdAt: row.createdAt = try commentDate(value, field: name)
                case .editedAt: row.editedAt = try commentDate(value, field: name)
                case .deletedAt: row.deletedAt = try commentDate(value, field: name)
                case .guestName:
                    let guest = try commentDecode(String?.self, value, field: name)
                    row.guestName = (guest?.isEmpty ?? true) ? nil : guest
                case .mentions:
                    break
                }
            } catch {
                skipped.append(field.rawValue)
            }
        }
        guard knownTask, knownAuthor, !row.taskID.rawValue.isEmpty else { return (nil, skipped) }
        return (row, skipped)
    }

    private static func commentDecode<T: Decodable>(_ type: T.Type, _ data: Data, field: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw LocalStoreError.corruptValue(field)
        }
    }

    /// Unix milliseconds or `null`.
    private static func commentDate(_ data: Data, field: String) throws -> Date? {
        try commentDecode(Double?.self, data, field: field).map { Date(timeIntervalSince1970: $0 / 1_000) }
    }
}

extension TaskComment {
    /// The comment as every store keeps it: dates at millisecond precision.
    var normalizedForStorage: TaskComment {
        var comment = self
        comment.createdAt = createdAt?.millisecondPrecision
        comment.editedAt = editedAt?.millisecondPrecision
        comment.deletedAt = deletedAt?.millisecondPrecision
        return comment
    }

    /// Thread order of a task's comments as stored: creation time, then ID.
    static func storedOrder(_ a: TaskComment, _ b: TaskComment) -> Bool {
        byCreation(a, b)
    }
}
