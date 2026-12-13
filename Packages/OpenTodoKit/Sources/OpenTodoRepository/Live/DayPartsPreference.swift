import Foundation
import OpenTodoPersistence
import OpenTodoSync

/// The account's `user_prefs.day_parts` (WP-27c, issue #100), as ``LiveRepository`` reads
/// it for ``Repository/groupsTodayByDayPart()``.
///
/// Where it lives upstream (v1.15.0): a string field of the `user_prefs` row (op type
/// `string` in internal/httpapi/testdata/v1_surface.json, `ops.user_prefs.day_parts`).
/// "Each user SHALL have a "Day parts" preference, off by default, stored as an additive
/// field of the personal preferences, synced to that user's devices only, editable
/// offline, converging by last-writer-wins and included in the export; an empty or
/// unknown value SHALL read as off and be kept" (openspec/specs/day-parts/spec.md, "Day
/// parts preference"). The web app writes `"on"` or `"off"` and reads only `"on"` as on
/// (web/src/lib/dayParts.ts, `dayPartsOn`, `setDayParts`). REST shows it as the boolean
/// `/api/v1/me` `day_parts`, which this client does not need: like the other `user_prefs`
/// fields it arrives through sync and is kept as a register of ``UserPreferences/entity``.
/// This client reads it and never writes it.
enum DayPartsPreference {
    /// The register's field name.
    static let field = "day_parts"

    /// `true` when the synced value is the string `"on"`; `false` without a value, for any
    /// other value and for a value that is not a string.
    static func isOn(in store: any LocalStore) async throws -> Bool {
        try await UserPrefsSwitch.isOn(field, in: store)
    }
}
