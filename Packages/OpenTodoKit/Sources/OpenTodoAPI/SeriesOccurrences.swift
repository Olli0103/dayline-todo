import Foundation
import OpenTodoModel

/// The answer of `GET /api/v1/tasks/{id}/occurrences` (issue #223): a repeating series'
/// dates in a range, as the server computes them with its port of the web app's
/// calculation.
///
/// Upstream docs/api.md v1.15.0, "A series' dates ahead": "The answer is `{"series_id",
/// "rule", "capped", "occurrences": [{"date", "time"?, "tz"?, "state", "record_id"?, "due"?,
/// "series_id"}]}` … `state` `current` for the task's own due date and `projected` for the
/// ones after it, in date order. Each occurrence names its `series_id`: past a split the
/// list continues into the series that continue the task … A date with an occurrence
/// record is listed by the date it stands for with `state` `open` …, `done` or `skipped`
/// …; no projection is listed on such a date"; pinned openapi.yaml `getTasksByIdOccurrences`
/// (`date` and `state` required). Only what this client reads is kept: the date, the
/// state and the series of each occurrence. An entry whose date is not `YYYY-MM-DD` or
/// that has no state is left out.
public struct SeriesOccurrences: Hashable, Sendable {
    public struct Occurrence: Hashable, Sendable {
        /// The date the occurrence stands for.
        public var date: CalendarDay
        /// `current`, `projected`, `open`, `done` or `skipped`; an open set.
        public var state: String
        /// The series the date belongs to: the one asked for, or past a split the piece
        /// that continues it. `nil` when the answer leaves it out.
        public var seriesID: TaskID?

        public init(date: CalendarDay, state: String, seriesID: TaskID?) {
            self.date = date
            self.state = state
            self.seriesID = seriesID
        }

        /// A date the series' rule produces after its current one ("`projected` for the
        /// ones after it").
        public var isProjected: Bool { state == "projected" }
    }

    /// The occurrences, in date order.
    public var occurrences: [Occurrence]

    public init(occurrences: [Occurrence]) {
        self.occurrences = occurrences
    }
}

extension SeriesOccurrences: Decodable {
    private enum CodingKeys: String, CodingKey { case occurrences }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try container.decode([[String: JSONValue]].self, forKey: .occurrences)
        occurrences = entries.compactMap { entry in
            guard case let .string(date)? = entry["date"], let day = CalendarDay(date),
                case let .string(state)? = entry["state"]
            else { return nil }
            var seriesID: TaskID?
            if case let .string(id)? = entry["series_id"], !id.isEmpty { seriesID = TaskID(id) }
            return Occurrence(date: day, state: state, seriesID: seriesID)
        }
    }
}

extension OpenTodoClient {
    /// The longest range the route answers, both ends counted (upstream
    /// internal/httpapi/occurrences.go v1.15.0, `occurrenceMaxDays`: "a range is at most
    /// 366 days", docs/api.md).
    public static let seriesOccurrenceMaximumDays = 366

    /// `GET /api/v1/tasks/{id}/occurrences?from=…&to=…`: the series' current, projected and
    /// recorded dates in the inclusive range (upstream docs/api.md v1.15.0, "A series' dates
    /// ahead"). Read only: "Every token scope that can read may call it; it writes
    /// nothing", so it is retried like every read.
    ///
    /// - Throws: ``OpenTodoRefusal`` `not_recurring` (400) for a task without a rule, or a
    ///   completed or deleted one; `invalid_input` (400) for a range the route refuses;
    ///   `not_found` (404); the rest of the taxonomy.
    public func seriesOccurrences(of taskID: TaskID, from: CalendarDay, to: CalendarDay) async throws
        -> SeriesOccurrences
    {
        let path = "/api/v1/tasks/" + Self.pathSegment(taskID.rawValue) + "/occurrences"
        let query = [QueryItem("from", from.description), QueryItem("to", to.description)]
        return try await send(
            Endpoint(method: .get, path: path, query: query) { response in
                do {
                    return try JSONDecoder().decode(SeriesOccurrences.self, from: response.body)
                } catch {
                    throw AppError.contract()
                }
            })
    }
}
