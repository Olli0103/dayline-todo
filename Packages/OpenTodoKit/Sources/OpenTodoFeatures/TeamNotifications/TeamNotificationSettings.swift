import Foundation
import Observation
import OpenTodoCredentials
import Synchronization

/// Where the team notification switches are kept (per device, not synced).
public protocol TeamNotificationPreferencesStore: Sendable {
    func load() -> TeamNotificationPreferences
    func save(_ preferences: TeamNotificationPreferences)
}

/// Where each account's ``TeamNotificationLog`` is kept, so the five-minute limit holds
/// across launches (a background refresh can launch the app minutes after the last run).
public protocol TeamNotificationLogStore: Sendable {
    func load(_ account: AccountID) -> TeamNotificationLog
    func save(_ log: TeamNotificationLog, for account: AccountID)
    /// Forgets every account's log (sign-out).
    func removeAll()
}

/// The switches and the logs in `UserDefaults`: no secrets, no names, only task IDs and
/// times under the account's random local ID.
public struct UserDefaultsTeamNotificationStore: TeamNotificationPreferencesStore, TeamNotificationLogStore,
    @unchecked Sendable
{
    // UserDefaults is thread-safe; it is not marked Sendable on every platform.
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "OpenTodoTeamNotifications") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> TeamNotificationPreferences {
        guard let data = defaults.data(forKey: key),
            let preferences = try? JSONDecoder().decode(TeamNotificationPreferences.self, from: data)
        else { return TeamNotificationPreferences() }
        return preferences
    }

    public func save(_ preferences: TeamNotificationPreferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key)
    }

    public func load(_ account: AccountID) -> TeamNotificationLog {
        guard let data = defaults.data(forKey: logKey),
            let logs = try? JSONDecoder().decode([String: TeamNotificationLog].self, from: data)
        else { return TeamNotificationLog() }
        return logs[account.rawValue] ?? TeamNotificationLog()
    }

    public func save(_ log: TeamNotificationLog, for account: AccountID) {
        // One account per device (owner decision D7): only the current account's log stays.
        guard let data = try? JSONEncoder().encode([account.rawValue: log]) else { return }
        defaults.set(data, forKey: logKey)
    }

    public func removeAll() {
        defaults.removeObject(forKey: logKey)
    }

    private var logKey: String { key + ".log" }
}

/// Switches and logs in memory (tests, previews).
public final class InMemoryTeamNotificationStore: TeamNotificationPreferencesStore, TeamNotificationLogStore {
    private let preferences: Mutex<TeamNotificationPreferences>
    private let logs = Mutex<[AccountID: TeamNotificationLog]>([:])

    public init(_ preferences: TeamNotificationPreferences = TeamNotificationPreferences()) {
        self.preferences = Mutex(preferences)
    }

    public func load() -> TeamNotificationPreferences { preferences.withLock { $0 } }
    public func save(_ preferences: TeamNotificationPreferences) { self.preferences.withLock { $0 = preferences } }
    public func load(_ account: AccountID) -> TeamNotificationLog {
        logs.withLock { $0[account] ?? TeamNotificationLog() }
    }
    public func save(_ log: TeamNotificationLog, for account: AccountID) { logs.withLock { $0[account] = log } }
    public func removeAll() { logs.withLock { $0 = [:] } }
}

/// Settings › Notifications › Shared Tasks: three switches, off by default, with the system
/// permission behind them, as for reminders (``ReminderSettingsModel``).
///
/// - Turning a switch **on** asks for permission the first time. When the user refuses, or
///   refused before, the switch stays off and ``authorization`` is
///   ``ReminderAuthorization/denied``, so the screen can say that notifications are off in
///   the system Settings.
/// - Turning one **off** never asks.
@Observable
@MainActor
public final class TeamNotificationSettingsModel {
    /// One switch.
    public enum Switch: Hashable, Sendable, CaseIterable {
        case assignedToMe
        case completedOrReopened
        case comments
    }

    /// The stored switches.
    public private(set) var preferences: TeamNotificationPreferences
    /// The system permission as last read (``refreshAuthorization()``).
    public private(set) var authorization: ReminderAuthorization = .notDetermined
    /// `true` while the system's permission question is shown.
    public private(set) var isRequestingPermission = false

    @ObservationIgnored private let store: any TeamNotificationPreferencesStore
    @ObservationIgnored private let center: any ReminderNotificationCenter

    public init(store: any TeamNotificationPreferencesStore, center: any ReminderNotificationCenter) {
        self.store = store
        self.center = center
        preferences = store.load()
    }

    /// Whether `item` is on.
    public func isOn(_ item: Switch) -> Bool {
        switch item {
        case .assignedToMe: preferences.assignedToMe
        case .completedOrReopened: preferences.completedOrReopened
        case .comments: preferences.comments
        }
    }

    /// Notifications are posted: a switch is on and the system allows notifications.
    public var postsNotifications: Bool {
        preferences.isAnyOn && authorization == .authorized
    }

    /// Reads the system permission again.
    public func refreshAuthorization() async {
        authorization = await center.authorization()
    }

    /// Turns `item` on (asking for permission when it was never asked) or off.
    /// - Returns: whether it is on afterwards.
    @discardableResult
    public func set(_ item: Switch, isOn: Bool) async -> Bool {
        guard isOn else {
            update(item, false)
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
        let on = status == .authorized
        update(item, on)
        return on
    }

    private func update(_ item: Switch, _ isOn: Bool) {
        var next = preferences
        switch item {
        case .assignedToMe: next.assignedToMe = isOn
        case .completedOrReopened: next.completedOrReopened = isOn
        case .comments: next.comments = isOn
        }
        guard next != preferences else { return }
        preferences = next
        store.save(next)
    }
}
