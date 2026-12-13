import Foundation
import OpenTodoModel

/// The task fields behind ``TaskServerFacts``, by their op-schema name (upstream
/// docs/sync.md v1.15.0, "Schema (v1)"). This client reads them and never writes them
/// (issue #77). Shared by the store's migration v5 (back-fill) and the sync engine's
/// row materializer.
package enum TaskFactField: String, CaseIterable, Hashable, Sendable {
    /// "recurrence rule string … or null".
    case recurrence
    /// "string (task id) or null".
    case seriesID = "series_id"
    /// "`YYYY-MM-DD` or null: on an occurrence record, the date of the occurrence it
    /// stands for".
    case occurrenceDate = "occurrence_date"
    /// "boolean, default false: on an occurrence record, the occurrence was skipped".
    case skipped
    /// "`""` (no document yet) or `"ydoc:v1:" + base64(…)`".
    case notesDoc = "notes_doc"
}

extension TaskServerFacts {
    /// The facts from the winning wire value (raw JSON) of each fact field; a missing
    /// field has its default.
    ///
    /// A value that does not decode is read on the safe side, so that a corrupt or
    /// unexpected value makes this client refuse more, never less: a non-null
    /// `recurrence`, `series_id` or `notes_doc` of another type counts as set, a
    /// `skipped` that is not `false` counts as skipped, and an unreadable
    /// `occurrence_date` counts as missing.
    package init(values: [TaskFactField: Data]) {
        func string(_ field: TaskFactField) -> (isSet: Bool, value: String?) {
            guard let data = values[field] else { return (false, nil) }
            let text: String?
            do {
                text = try JSONDecoder().decode(String?.self, from: data)
            } catch {
                return (true, nil)
            }
            guard let text, !text.isEmpty else { return (false, nil) }
            return (true, text)
        }
        let recurrence = string(.recurrence)
        let series = string(.seriesID)
        let date = string(.occurrenceDate)
        var skipped = false
        if let data = values[.skipped] {
            do {
                skipped = try JSONDecoder().decode(Bool?.self, from: data) ?? false
            } catch {
                skipped = true
            }
        }
        self.init(
            recurrence: recurrence.isSet ? (recurrence.value ?? "?") : nil,
            seriesID: series.isSet ? TaskID(series.value ?? "") : nil,
            occurrenceDate: date.value.flatMap(CalendarDay.init),
            isSkipped: skipped,
            hasNoteDocument: string(.notesDoc).isSet
        )
    }
}
