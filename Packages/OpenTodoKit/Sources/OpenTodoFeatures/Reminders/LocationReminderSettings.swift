import Foundation
import Observation
import Synchronization

// Settings › Notifications › Location Reminders › On this phone (WP-46, issue #93).
//
// Upstream docs/location-reminders.md v1.15.0: they fire "after you turn on **Settings →
// Notifications → Location reminders → On this phone**". "Turning it on first explains what
// the location is used for, then asks for location access. Choose **Allow all the time**:
// with only "While using the app" nothing is watched, and the setting tells you how to
// change it." docs/android-app.md: "the app explains what the location is for, then
// Android asks twice, first for your location …, then for **Allow all the time** … Without
// **Allow all the time** nothing is watched and the setting says so, with **Open
// settings**."

/// The location permission, as the setting needs it.
public enum LocationAccess: Hashable, Sendable {
    /// Never asked.
    case notDetermined
    /// "While Using the App": not enough to watch places in the background.
    case whenInUse
    /// "Always".
    case always
    /// Refused, or Location Services are off on the device.
    case denied
    /// Not allowed on this device (parental controls, device management).
    case restricted
}

/// The system's location permission. The app implements it with `CLLocationManager`;
/// tests use a fake.
public protocol LocationAuthorizer: Sendable {
    /// The current permission.
    func access() async -> LocationAccess
    /// Asks for "While Using the App"; returns the permission afterwards.
    func requestWhenInUse() async -> LocationAccess
    /// Asks to upgrade to "Always"; returns the permission afterwards. iOS shows that
    /// question once; later requests return at once.
    func requestAlways() async -> LocationAccess
}

/// This phone's location reminder setting: off by default, per device, not synced.
public struct LocationReminderPreferences: Hashable, Sendable, Codable {
    /// "On this phone".
    public var isEnabled: Bool
    /// iOS showed its question for "Always" on this install. It shows it once, so from then
    /// on only the system Settings can change the permission (finding D-11: kept across
    /// launches). Forgotten when the location permission is reset (`notDetermined`).
    public var alwaysWasAsked: Bool

    public init(isEnabled: Bool = false, alwaysWasAsked: Bool = false) {
        self.isEnabled = isEnabled
        self.alwaysWasAsked = alwaysWasAsked
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, alwaysWasAsked
    }

    /// Reads preferences stored before ``alwaysWasAsked`` existed, too.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        alwaysWasAsked = try container.decodeIfPresent(Bool.self, forKey: .alwaysWasAsked) ?? false
    }
}

/// Where the preferences are kept.
public protocol LocationReminderPreferencesStore: Sendable {
    func load() -> LocationReminderPreferences
    func save(_ preferences: LocationReminderPreferences)
}

/// Keeps the preferences in `UserDefaults` (no secrets, nothing per account).
public struct UserDefaultsLocationReminderPreferencesStore: LocationReminderPreferencesStore, @unchecked Sendable {
    // UserDefaults is thread-safe; it is not marked Sendable on every platform.
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "OpenTodoLocationReminderPreferences") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> LocationReminderPreferences {
        guard let data = defaults.data(forKey: key),
            let preferences = try? JSONDecoder().decode(LocationReminderPreferences.self, from: data)
        else { return LocationReminderPreferences() }
        return preferences
    }

    public func save(_ preferences: LocationReminderPreferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Preferences in memory (tests, previews).
public final class InMemoryLocationReminderPreferencesStore: LocationReminderPreferencesStore {
    private let stored: Mutex<LocationReminderPreferences>

    public init(_ preferences: LocationReminderPreferences = LocationReminderPreferences()) {
        stored = Mutex(preferences)
    }

    public func load() -> LocationReminderPreferences { stored.withLock { $0 } }
    public func save(_ preferences: LocationReminderPreferences) { stored.withLock { $0 = preferences } }
}

/// What the setting says, and whether places are watched.
public enum LocationReminderStatus: Hashable, Sendable {
    /// Off (the default): nothing is watched and location is never asked for.
    case off
    /// On, but the location permission is not "Always" (`access` says what it is): nothing
    /// is watched; the setting says how to change it, with Open Settings.
    case needsAlways(LocationAccess)
    /// On with "Always", but notifications for the app are off in the system Settings:
    /// nothing is watched, since a crossing could not be shown.
    case needsNotifications
    /// On and watching `watching` places (zero while no reminder is armed).
    case on(watching: Int)
    /// On, with more armed reminders (`armed`) than the phone can watch: the nearest
    /// `watching` are watched, picked again when the phone travels.
    case tooManyPlaces(watching: Int, armed: Int)

    /// The status for the setting, the permissions and the number of armed reminders.
    public static func derive(
        isEnabled: Bool, access: LocationAccess, notifications: ReminderAuthorization, armed: Int,
        limit: Int = LocationReminderSelection.limit
    ) -> LocationReminderStatus {
        guard isEnabled else { return .off }
        guard access == .always else { return .needsAlways(access) }
        guard notifications == .authorized else { return .needsNotifications }
        let armed = max(0, armed)
        return armed > limit ? .tooManyPlaces(watching: limit, armed: armed) : .on(watching: armed)
    }

    /// Places are watched.
    public var isWatching: Bool {
        switch self {
        case .on, .tooManyPlaces: true
        case .off, .needsAlways, .needsNotifications: false
        }
    }

    /// The fix is in the system Settings (the app cannot ask again): a refused or
    /// restricted location permission, "While Using the App" after the question for
    /// "Always" was asked, or notifications that are off.
    public func needsSystemSettings(alwaysWasAsked: Bool) -> Bool {
        switch self {
        case .needsNotifications: true
        case .needsAlways(.denied), .needsAlways(.restricted): true
        case .needsAlways(.whenInUse): alwaysWasAsked
        case .needsAlways: false
        case .off, .on, .tooManyPlaces: false
        }
    }
}

/// The setting "Location Reminders · On this phone" with its permission flow (iPhone).
///
/// - Turning it **on** shows the explanation first (``isExplaining``) unless location is
///   already allowed "Always" and notifications are allowed. **Continue** asks, as needed
///   and in this order, for notifications, for "While Using the App" and then for
///   "Always", and turns the setting on whatever the answers were: without "Always"
///   ``status`` is ``LocationReminderStatus/needsAlways(_:)`` and nothing is watched,
///   which is upstream's behaviour. **Not Now** leaves it off.
/// - Turning it **off** never asks and stops watching.
/// - ``refresh()`` reads both permissions again (at launch and when the app becomes
///   active: the user may have changed them in the system Settings).
/// - ``onChange`` reports every change of what is watched: the preference, a permission,
///   so the coordinator picks the places again or stops.
@Observable
@MainActor
public final class LocationReminderSettingsModel {
    public private(set) var preferences: LocationReminderPreferences
    /// The location permission as last read.
    public private(set) var access: LocationAccess = .notDetermined
    /// The notification permission as last read.
    public private(set) var notifications: ReminderAuthorization = .notDetermined
    /// How many location reminders are armed (set by the coordinator after each pick).
    public private(set) var armedCount = 0
    /// The explanation is shown: the user turned the setting on.
    public private(set) var isExplaining = false
    /// The system's questions are being asked.
    public private(set) var isRequestingPermission = false
    /// The question for "Always" was asked on this install, so iOS will not show it again:
    /// only the system Settings can change it. Kept with the preferences (finding D-11).
    public var alwaysWasAsked: Bool { preferences.alwaysWasAsked }

    /// Called after every change of the preference or a permission.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    @ObservationIgnored private let store: any LocationReminderPreferencesStore
    @ObservationIgnored private let authorizer: any LocationAuthorizer
    @ObservationIgnored private let notificationCenter: any ReminderNotificationCenter

    public init(
        store: any LocationReminderPreferencesStore, authorizer: any LocationAuthorizer,
        notifications: any ReminderNotificationCenter
    ) {
        self.store = store
        self.authorizer = authorizer
        self.notificationCenter = notifications
        preferences = store.load()
    }

    /// What the setting says now.
    public var status: LocationReminderStatus {
        .derive(isEnabled: preferences.isEnabled, access: access, notifications: notifications, armed: armedCount)
    }

    /// The fix is in the system Settings (show Open Settings).
    public var needsSystemSettings: Bool { status.needsSystemSettings(alwaysWasAsked: alwaysWasAsked) }

    /// Reads both permissions again.
    public func refresh() async {
        let access = await authorizer.access()
        let notifications = await notificationCenter.authorization()
        set(access: access, notifications: notifications)
    }

    /// The switch was turned on or off.
    public func setEnabled(_ isEnabled: Bool) async {
        guard isEnabled else {
            isExplaining = false
            update(isEnabled: false)
            return
        }
        guard !preferences.isEnabled else { return }
        await refresh()
        if access == .always, notifications == .authorized {
            update(isEnabled: true)
        } else {
            isExplaining = true
        }
    }

    /// The explanation's Continue: asks what is missing, then turns the setting on.
    public func continueFromExplanation() async {
        guard isExplaining else { return }
        await askAndEnable()
    }

    /// The setting is on but location is not allowed "Always" and the app may still ask
    /// (``needsSystemSettings`` is `false`): asks again.
    public func askAgain() async {
        guard preferences.isEnabled, case .needsAlways = status, !needsSystemSettings else { return }
        await askAndEnable()
    }

    private func askAndEnable() async {
        guard !isRequestingPermission else { return }
        isRequestingPermission = true
        var notifications = await notificationCenter.authorization()
        if notifications == .notDetermined {
            let allowed = await notificationCenter.requestAuthorization()
            notifications = allowed ? .authorized : await notificationCenter.authorization()
            if !allowed, notifications == .notDetermined { notifications = .denied }
        }
        var access = await authorizer.access()
        if access == .notDetermined {
            access = await authorizer.requestWhenInUse()
        }
        if access == .whenInUse {
            update { $0.alwaysWasAsked = true }
            access = await authorizer.requestAlways()
        }
        isRequestingPermission = false
        isExplaining = false
        set(access: access, notifications: notifications, reports: false)
        update(isEnabled: true, forceReport: true)
    }

    /// The explanation's Not Now: the setting stays off.
    public func cancelExplanation() {
        isExplaining = false
    }

    /// The coordinator's latest pick: how many reminders are armed.
    public func setArmedCount(_ count: Int) {
        armedCount = max(0, count)
    }

    private func set(access: LocationAccess, notifications: ReminderAuthorization, reports: Bool = true) {
        // Reset in the system Settings: iOS asks for "Always" again after the next "While
        // Using the App".
        if access == .notDetermined { update { $0.alwaysWasAsked = false } }
        guard access != self.access || notifications != self.notifications else { return }
        self.access = access
        self.notifications = notifications
        if reports { onChange?() }
    }

    private func update(isEnabled: Bool, forceReport: Bool = false) {
        var next = preferences
        next.isEnabled = isEnabled
        guard next != preferences else {
            if forceReport { onChange?() }
            return
        }
        preferences = next
        store.save(next)
        onChange?()
    }

    /// Stores whether "Always" was asked; nothing that is watched changes with it.
    private func update(_ change: (inout LocationReminderPreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        store.save(next)
    }
}
