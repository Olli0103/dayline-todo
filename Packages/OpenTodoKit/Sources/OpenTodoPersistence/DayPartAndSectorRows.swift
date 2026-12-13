import Foundation
import OpenTodoModel

// The task fields `day_part` and `sector` from their synced registers (WP-27c, issue
// #100). Shared by the store's migration v9 (back-fill) and the sync engine's row
// materializer (`TaskField`), so both derive the same values.

extension SyncedRows {
    /// A `day_part` value: `"morning"`, `"afternoon"` or `null`. Any other string reads as
    /// no part ("an unknown value reads as none", upstream web/src/lib/dayParts.ts v1.15.0).
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that is not a string or
    ///   `null`.
    package static func dayPart(_ value: Data) throws -> DayPart? {
        try string(value, field: "task.day_part").flatMap(DayPart.init(wireValue:))
    }

    /// A `sector` value: a period, `""` or `null` (no sector). Any other non-empty string is
    /// kept as it came (``TimeSector``).
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that is not a string or
    ///   `null`.
    package static func sector(_ value: Data) throws -> TimeSector? {
        try string(value, field: "task.sector").flatMap(TimeSector.init(wireValue:))
    }

    private static func string(_ value: Data, field: String) throws -> String? {
        do {
            return try JSONDecoder().decode(String?.self, from: value)
        } catch {
            throw LocalStoreError.corruptValue(field)
        }
    }
}
