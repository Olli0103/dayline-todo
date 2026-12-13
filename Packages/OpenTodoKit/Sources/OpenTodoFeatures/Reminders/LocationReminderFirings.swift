import Foundation
import OpenTodoModel
import Synchronization

// When a location reminder fires (WP-46, issue #93). Upstream docs/location-reminders.md
// v1.15.0: "Every time you cross the circle in the reminder's direction it fires again, at
// most once an hour, so a GPS jump at the edge doesn't notify you three times."
// docs/android-app.md: "a crossing fires at most once an hour per reminder".

/// What the phone remembers about its watched circles, on the device and per account
/// (``AccountDataFolder/locationReminderFirings``): when each reminder last fired (the
/// hourly limit) and on which side of each circle the device was last seen (so the first
/// report of a newly watched circle is not taken for a crossing).
///
/// No position is kept: only "inside" or "outside" per reminder, and times.
public struct LocationFiringLog: Hashable, Sendable, Codable {
    /// When each reminder last fired, by reminder ID.
    public var lastFired: [String: Date]
    /// The side of each watched circle the device was last on, by reminder ID.
    public var states: [String: RegionState]

    public init(lastFired: [String: Date] = [:], states: [String: RegionState] = [:]) {
        self.lastFired = lastFired
        self.states = states
    }

    public func lastFired(_ reminderID: ReminderID) -> Date? { lastFired[reminderID.rawValue] }
    public func state(_ reminderID: ReminderID) -> RegionState? { states[reminderID.rawValue] }

    public mutating func setState(_ state: RegionState?, for reminderID: ReminderID) {
        states[reminderID.rawValue] = state
    }

    /// Keeps the states of `watched` reminders only, and firing times no older than the
    /// hourly limit (older ones no longer hold anything back).
    public mutating func prune(watched: Set<ReminderID>, now: Date, throttle: TimeInterval = LocationCrossing.throttle)
    {
        let keys = Set(watched.map(\.rawValue))
        states = states.filter { keys.contains($0.key) }
        lastFired = lastFired.filter { now.timeIntervalSince($0.value) < throttle }
    }
}

/// Whether a reported change of side fires a reminder.
public enum LocationCrossing {
    /// "at most once an hour".
    public static let throttle: TimeInterval = 60 * 60

    public enum Outcome: Hashable, Sendable {
        /// A crossing in the reminder's direction: notify.
        case fire
        /// A crossing in the reminder's direction within an hour of the last firing.
        case throttled
        /// Not a crossing in the reminder's direction: the first report of a circle, the
        /// same side again, the other direction, or an unknown side.
        case ignored
    }

    /// Decides a report that the device is now on side `new` of a circle it was last seen
    /// on side `previous` of (`nil`: never seen, or the monitor lost track).
    ///
    /// A crossing needs both sides known and different, and ending on the side the
    /// direction names (`arrive`: inside, `leave`: outside). It fires unless the reminder
    /// fired less than ``throttle`` ago. A last firing in the future (the clock was set
    /// back) holds nothing back.
    public static func evaluate(
        new: RegionState?, previous: RegionState?, direction: LocationReminderDirection, lastFired: Date?,
        now: Date, throttle: TimeInterval = throttle
    ) -> Outcome {
        guard let new, let previous, new != previous, new == direction.crossesInto else { return .ignored }
        if let lastFired, lastFired <= now, now.timeIntervalSince(lastFired) < throttle { return .throttled }
        return .fire
    }
}

/// Where the firing log is kept.
public protocol LocationFiringStore: Sendable {
    func load() -> LocationFiringLog
    func save(_ log: LocationFiringLog)
}

/// The log in memory (tests, and an account without a data folder).
public final class InMemoryLocationFiringStore: LocationFiringStore {
    private let stored: Mutex<LocationFiringLog>

    public init(_ log: LocationFiringLog = LocationFiringLog()) {
        stored = Mutex(log)
    }

    public func load() -> LocationFiringLog { stored.withLock { $0 } }
    public func save(_ log: LocationFiringLog) { stored.withLock { $0 = log } }
}

/// The log in one small JSON file in the account's data folder, written atomically.
///
/// A missing or damaged file reads as an empty log (at worst one notification more).
/// The file's folder is created inside the account folder only while that folder exists,
/// so a write that comes after sign-out deleted the account's data never brings it back.
public struct FileLocationFiringStore: LocationFiringStore {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> LocationFiringLog {
        guard let data = try? Data(contentsOf: url),
            let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == Self.version
        else { return LocationFiringLog() }
        return stored.log
    }

    public func save(_ log: LocationFiringLog) {
        guard let data = try? JSONEncoder().encode(Stored(version: Self.version, log: log)) else { return }
        if (try? data.write(to: url, options: .atomic)) != nil { return }
        // The folder may not exist yet; never create the account folder itself.
        let folder = url.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try? data.write(to: url, options: .atomic)
    }

    private static let version = 1

    private struct Stored: Codable {
        var version: Int
        var log: LocationFiringLog
    }
}

extension AccountDataFolder {
    /// The account's location reminder log (``FileLocationFiringStore``, WP-46): firing
    /// times and sides of the watched circles, never a position.
    public var locationReminderFirings: URL {
        url.appendingPathComponent("LocationReminders", isDirectory: true)
            .appendingPathComponent("firings.json", isDirectory: false)
    }
}
