import Foundation
import OpenTodoModel

/// The answer of `GET /api/v1/workspaces/{id}/activity`: `{events, more, cursor?}` (pinned
/// openapi.yaml v1.15.0; upstream docs/api.md, "Workspace activity"). An event that does
/// not decode is skipped, so one odd event never hides the others.
struct WorkspaceActivityAnswer: Decodable {
    var events: LenientArray<WireActivityEvent>
    var more: Bool
    var cursor: String?
}

/// One event. The schema types `changes[].from` and `to` as strings, but the server sends
/// each field's own JSON value (internal/activity/activity.go, `json.RawMessage`).
struct WireActivityEvent: Decodable {
    struct Change: Decodable {
        var field: String
        var to: JSONValue?
    }

    var id: String
    var kind: String
    var actor: String?
    var actorName: String?
    var device: String?
    var entity: String
    var entityId: String
    var taskId: String?
    var taskTitle: String?
    var projectId: String?
    var projectName: String?
    var minutes: Double?
    var ts: Double
    var changes: [Change]?

    func model() -> ActivityEvent {
        let values = Dictionary(
            (changes ?? []).map { ($0.field, $0.to ?? .null) }, uniquingKeysWith: { _, last in last })
        var assignee: UserID?
        if case let .string(id)? = values["assignee_id"], !id.isEmpty { assignee = UserID(id) }
        return ActivityEvent(
            id: id, kind: kind(values), actor: ActivityActor(accountID: actor, device: device),
            actorName: actorName.nonEmpty, entity: entity, entityID: entityId,
            taskID: taskId.nonEmpty.map { TaskID($0) },
            taskTitle: taskTitle, projectID: projectId.nonEmpty.map { ProjectID($0) },
            projectName: projectName.nonEmpty,
            date: Date(timeIntervalSince1970: ts / 1_000), minutes: minutes.map { Int($0.rounded()) },
            assigneeID: assignee, deletesEntity: !values["deleted_at", default: .null].isNull)
    }

    /// Completing one occurrence of a repeating task writes a new record with both
    /// `created_at` and `completed_at`, which the server's rule names `created` (`classify`
    /// asks for `created_at` first). The change itself says it was a completion. A skipped
    /// occurrence is not one.
    private func kind(_ values: [String: JSONValue]) -> ActivityKind {
        let isFinishedOccurrence =
            kind == ActivityKind.created.rawValue && entity == "task"
            && !values["series_id", default: .null].isNull && !values["completed_at", default: .null].isNull
        guard isFinishedOccurrence else { return ActivityKind(kind) }
        return values["skipped"] == .bool(true) ? .edited : .completed
    }
}

extension String? {
    fileprivate var nonEmpty: String? { self?.isEmpty == false ? self : nil }
}

extension JSONValue {
    fileprivate var isNull: Bool { self == .null }
}

extension OpenTodoClient {
    /// The most events one page may hold (docs/api.md: "`limit` — 1–200").
    public static let activityPageLimit = 200

    /// `GET /api/v1/workspaces/{id}/activity`: every actor's changes in the workspace's
    /// projects and Inbox that the account may read, newest first (server 1.6.0 or later,
    /// this client's minimum).
    ///
    /// The route has no filter for the Inbox alone, and names a completed occurrence
    /// `created` (``WireActivityEvent``). So the request asks for a superset and the page
    /// holds only what `query` matches: it can be empty while ``ActivityPage/next`` is set.
    ///
    /// - Throws: ``OpenTodoRefusal`` `not_found` for a workspace the account is not in,
    ///   `token_restricted` for a workspace token; the ``AppError`` taxonomy.
    public func workspaceActivity(
        _ workspace: WorkspaceID, query: ActivityQuery, cursor: String? = nil,
        limit: Int = OpenTodoClient.activityPageLimit
    ) async throws -> ActivityPage {
        var items = [QueryItem("limit", String(min(max(limit, 1), Self.activityPageLimit)))]
        if let cursor { items.append(QueryItem("cursor", cursor)) }
        // Both bounds are inclusive on the server, in whole milliseconds.
        if let from = query.from { items.append(QueryItem("from", String(Self.milliseconds(from)))) }
        if let until = query.until { items.append(QueryItem("to", String(Self.milliseconds(until) - 1))) }
        if case let .project(id) = query.project { items.append(QueryItem("project", id.rawValue)) }
        if let actor = query.actor { items.append(QueryItem("actor", actor.rawValue)) }
        if !query.categories.isEmpty {
            var categories = query.categories
            if categories.contains(.completed) || categories.contains(.other) { categories.insert(.created) }
            let names = ActivityCategory.allCases.filter(categories.contains).map(\.rawValue)
            items.append(QueryItem("kind", names.joined(separator: ",")))
        }
        let path = "/api/v1/workspaces/" + Self.pathSegment(workspace.rawValue) + "/activity"
        return try await send(
            Endpoint(method: .get, path: path, query: items) { response in
                guard let answer = try? JSONDecoder().decode(WorkspaceActivityAnswer.self, from: response.body) else {
                    throw AppError.contract()
                }
                let next = answer.more ? answer.cursor.nonEmpty : nil
                return ActivityPage(
                    events: answer.events.elements.map { $0.model() }.filter(query.matches),
                    next: next.map { ActivityCursor(workspaceID: workspace, value: $0) })
            })
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }
}
