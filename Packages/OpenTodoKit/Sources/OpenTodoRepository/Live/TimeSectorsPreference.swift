import Foundation
import OpenTodoPersistence
import OpenTodoSync

/// The account's `user_prefs.time_sectors` (issue #166), as ``LiveRepository`` reads it for
/// ``Repository/offersTimeSectors()``. Modelled like `user_prefs.day_parts`
/// (``DayPartsPreference``).
///
/// Where it lives upstream (v1.15.0): a string field of the `user_prefs` row
/// (internal/sync/ops.go: "Time sectors (OpenSpec change time-sectors, design D7): "on"
/// shows the Sector segment, the planning list's Time sectors source, the quick-add sector
/// phrases and the review's sector section; empty or any other value reads as off and is
/// kept. Sectors on tasks keep working either way."). openspec/specs/time-sectors/spec.md,
/// "Time sectors switch": "Each user SHALL have the preference `time_sectors`, an additive
/// user_prefs field. Empty or any unknown value means off, `on` means on, and a client SHALL
/// keep an unknown value unchanged." The web app writes `"on"` or `""` and reads only `"on"`
/// as on (web/src/lib/sectorPrefs.ts, `setTimeSectors`; web/src/lib/sectorNames.ts,
/// `timeSectorsOn`). REST shows it as `/api/v1/me` `time_sectors`, which this client does
/// not need: it arrives through sync and is kept as a register of
/// ``UserPreferences/entity``. This client reads it and never writes it.
enum TimeSectorsPreference {
    /// The register's field name.
    static let field = "time_sectors"

    /// `true` when the synced value is the string `"on"`; `false` without a value, for any
    /// other value and for a value that is not a string.
    static func isOn(in store: any LocalStore) async throws -> Bool {
        try await UserPrefsSwitch.isOn(field, in: store)
    }
}

/// A `user_prefs` string field that is on only when it is `"on"` (`day_parts`,
/// `time_sectors`).
enum UserPrefsSwitch {
    /// `true` when the synced register of `field` is the string `"on"`; `false` without a
    /// value, for any other value and for a value that is not a string.
    static func isOn(_ field: String, in store: any LocalStore) async throws -> Bool {
        let register = try await store.write { tx in try tx.fieldRegister(UserPreferences.entity, field: field) }
        guard let register, let text = try? JSONDecoder().decode(String.self, from: register.value) else {
            return false
        }
        return text == "on"
    }
}
