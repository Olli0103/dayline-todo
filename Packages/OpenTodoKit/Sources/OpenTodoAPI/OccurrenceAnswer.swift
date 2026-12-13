import Foundation
import OpenTodoModel

/// The answer to an occurrence action (``OpenTodoClient/actOnOccurrence(_:taskID:date:completedAt:)``,
/// issue #221): the task the server wrote, as its JSON fields (upstream
/// internal/httpapi/occurrence_actions.go v1.15.0, `writeOccurrencePlan`: "answers the
/// record (the series when no record is written: a plain series' skip, or the end of
/// the series)").
///
/// Only the ID is typed. The rows come from the ops the server wrote, which the next sync
/// pulls; the fields are kept to tell when that has happened.
public struct OccurrenceAnswer: Hashable, Sendable {
    /// The record, or the series.
    public var id: TaskID
    /// Every field of the answer, as sent.
    public var fields: [String: JSONValue]

    public init(id: TaskID, fields: [String: JSONValue]) {
        self.id = id
        self.fields = fields
    }
}

extension OpenTodoClient {
    /// A single Watch occurrence attempt. The caller reconciles an unknown outcome before retrying.
    public func actOnWatchOccurrence(_ action: OccurrenceAction) async throws -> OccurrenceAnswer {
        let path = "/api/v1/tasks/" + Self.pathSegment(action.seriesID.rawValue) + "/occurrences/"
            + action.date.description + "/" + action.kind.rawValue
        let body = ["completed_at": Int64((action.at.timeIntervalSince1970 * 1_000).rounded())]
        let endpoint = Endpoint(method: .post, path: path, body: try Self.encode(body), safeToRetry: false) { response in
            let fields = try JSONDecoder().decode([String: JSONValue].self, from: response.body)
            guard case let .string(id)? = fields["id"], !id.isEmpty else { throw AppError.contract() }
            return OccurrenceAnswer(id: TaskID(id), fields: fields)
        }
        return try await send(endpoint)
    }
}
