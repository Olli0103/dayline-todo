import Foundation

/// The weekday the When picker's **Weekend** sets (owner decision, 2026-12-07):
/// Saturday unless the user chooses another day. It does not follow the device
/// calendar's weekend.
///
/// The raw value is the weekday as `Calendar` counts it (1 = Sunday … 7 = Saturday), so
/// the preference is a plain integer in `UserDefaults` and works with `@AppStorage`.
public enum WhenWeekendDay: Int, CaseIterable, Hashable, Sendable {
    case sunday = 1
    case monday
    case tuesday
    case wednesday
    case thursday
    case friday
    case saturday

    /// Saturday.
    public static let `default`: WhenWeekendDay = .saturday
}

/// The When picker's app-local preferences (WP-37b): stored in `UserDefaults` on this
/// device only. Not synced and not a server field.
///
/// - ``weekendDay``: key ``weekendDayKey`` (`"when.weekendDay"`), an `Int` holding
///   ``WhenWeekendDay/rawValue``. Missing or unknown values read as Saturday. The
///   Settings screen to change it comes with WP-42 (#87).
public struct WhenPreferences {
    /// The `UserDefaults` key of ``weekendDay``.
    public static let weekendDayKey = "when.weekendDay"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The day Weekend sets; Saturday until the user chooses another.
    public var weekendDay: WhenWeekendDay {
        get { WhenWeekendDay(rawValue: defaults.integer(forKey: Self.weekendDayKey)) ?? .default }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.weekendDayKey) }
    }
}
