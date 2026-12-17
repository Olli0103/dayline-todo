import Foundation
import Observation
import Synchronization

/// This device's reminder settings (Settings › Notifications; issue #156). Off by default:
/// "Ask for notification permission only when the user turns reminders on" (issue #26).
/// Titles are off in this type's defaults, so the lock screen shows "Dayline reminder" and
/// no task; a new install starts with them on (``UserDefaultsReminderPreferencesStore``,
/// TestFlight feedback TF-2b).
///
/// Upstream's iPhone app has the same two switches on the device: "**Settings →
/// Notifications** in the app turns them off, and turns the task names off" (docs/ios-app.md
/// v1.16.0). They are not synced.
public struct ReminderPreferences: Hashable, Sendable, Codable {
    /// Reminders arrive as notifications on this device.
    public var isEnabled: Bool
    /// Notifications show the task's title (never for an encrypted title).
    public var showsTitles: Bool

    public init(isEnabled: Bool = false, showsTitles: Bool = false) {
        self.isEnabled = isEnabled
        self.showsTitles = showsTitles
    }
}

/// Where the preferences are kept.
public protocol ReminderPreferencesStore: Sendable {
    func load() -> ReminderPreferences
    func save(_ preferences: ReminderPreferences)
}

/// Keeps the preferences in `UserDefaults` (no secrets, nothing per account).
///
/// What a device starts with is decided at its first launch and saved at once
/// (TestFlight feedback TF-2b): a new install shows titles, because iOS and macOS hide a
/// notification's preview on a locked device by themselves ("Show Previews: When
/// Unlocked"), and the switch stays for anyone who wants no titles at all. An install that
/// was used before (its onboarding is finished, ``UserDefaultsOnboardingStorage``) and never
/// changed the switch keeps what it had: titles off. Saved preferences are never changed.
public struct UserDefaultsReminderPreferencesStore: ReminderPreferencesStore, @unchecked Sendable {
    // UserDefaults is thread-safe; it is not marked Sendable on every platform.
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "OpenTodoReminderPreferences") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> ReminderPreferences {
        guard let data = defaults.data(forKey: key) else {
            let isNewInstall = !defaults.bool(forKey: UserDefaultsOnboardingStorage.completedKey)
            let preferences = ReminderPreferences(showsTitles: isNewInstall)
            save(preferences)
            return preferences
        }
        return (try? JSONDecoder().decode(ReminderPreferences.self, from: data)) ?? ReminderPreferences()
    }

    public func save(_ preferences: ReminderPreferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Preferences in memory (tests, previews).
public final class InMemoryReminderPreferencesStore: ReminderPreferencesStore {
    private let stored: Mutex<ReminderPreferences>

    public init(_ preferences: ReminderPreferences = ReminderPreferences()) {
        stored = Mutex(preferences)
    }

    public func load() -> ReminderPreferences { stored.withLock { $0 } }
    public func save(_ preferences: ReminderPreferences) { stored.withLock { $0 = preferences } }
}

/// The Notifications settings: reminders on or off and whether they show titles, with the
/// system permission behind them. A Settings screen binds to it (the screen itself is
/// issue #131).
///
/// - Turning reminders **on** asks for permission the first time
///   (``ReminderNotificationCenter/requestAuthorization()``). When the user refuses, or
///   refused before, reminders stay off and ``authorization`` is ``ReminderAuthorization/denied``,
///   so the screen can say that notifications are off in the system Settings.
/// - Turning them **off** never asks.
/// - ``onChange`` reports every change of the preferences; the coordinator reschedules or
///   removes the notifications.
@Observable
@MainActor
public final class ReminderSettingsModel {
    /// The stored preferences.
    public private(set) var preferences: ReminderPreferences
    /// The system permission as last read (``refreshAuthorization()``).
    public private(set) var authorization: ReminderAuthorization = .notDetermined
    /// `true` while the system's permission question is shown.
    public private(set) var isRequestingPermission = false

    /// Called after every change of ``preferences``.
    @ObservationIgnored public var onChange: (@MainActor (ReminderPreferences) -> Void)?

    @ObservationIgnored private let store: any ReminderPreferencesStore
    @ObservationIgnored private let center: any ReminderNotificationCenter

    public init(store: any ReminderPreferencesStore, center: any ReminderNotificationCenter) {
        self.store = store
        self.center = center
        preferences = store.load()
    }

    /// Reminders are on and the system allows notifications: notifications are scheduled.
    public var schedulesReminders: Bool {
        preferences.isEnabled && authorization == .authorized
    }

    /// Reads the system permission again (at launch and when the app becomes active: the
    /// user may have changed it in the system Settings).
    public func refreshAuthorization() async {
        authorization = await center.authorization()
    }

    /// Turns reminders on (asking for permission when it was never asked) or off.
    /// - Returns: whether reminders are on afterwards.
    @discardableResult
    public func setRemindersEnabled(_ isEnabled: Bool) async -> Bool {
        guard isEnabled else {
            update { $0.isEnabled = false }
            return false
        }
        var status = await center.authorization()
        if status == .notDetermined {
            isRequestingPermission = true
            let allowed = await center.requestAuthorization()
            isRequestingPermission = false
            status = allowed ? .authorized : await center.authorization()
            if !allowed, status == .notDetermined { status = .denied }
        }
        authorization = status
        let isOn = status == .authorized
        update { $0.isEnabled = isOn }
        return isOn
    }

    /// Shows or hides task titles in reminder notifications.
    public func setShowsTitles(_ showsTitles: Bool) {
        update { $0.showsTitles = showsTitles }
    }

    private func update(_ change: (inout ReminderPreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        store.save(next)
        onChange?(next)
    }
}
