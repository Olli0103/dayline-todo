import Foundation
import OpenTodoModel
import Synchronization
@testable import OpenTodoFeatures

// Invented places on open sea around 0° 0°, measured in metres from there: no address,
// no real place.

/// About one metre of latitude in degrees at the equator.
private let degreesPerMetre = 1 / 111_195.08

/// A point `north` and `east` metres from 0° 0°.
func point(north: Double = 0, east: Double = 0) -> Coordinate {
    Coordinate(latitude: north * degreesPerMetre, longitude: east * degreesPerMetre)
}

func placeTask(
    _ id: String, title: String? = nil, at coordinate: Coordinate? = point(), name: String? = "Post office",
    placeID: PlaceID? = nil, projectID: ProjectID? = nil, completed: Bool = false, deleted: Bool = false
) -> TaskItem {
    var task = reminderTask(id, title: title, projectID: projectID, completed: completed, deleted: deleted)
    task.location = TaskLocation(name: name, coordinate: coordinate, placeID: placeID)
    return task
}

func locationReminder(
    _ id: String, task: String, kind: ReminderKind = .arrive, radius: Int? = 150, dismissed: Bool = false,
    deleted: Bool = false
) -> Reminder {
    Reminder(
        id: ReminderID(id), taskID: TaskID(task), kind: kind, radiusMeters: radius,
        dismissedAt: dismissed ? reminderNow.adding(minutes: -10) : nil, createdAt: reminderNow.adding(days: -1),
        deletedAt: deleted ? reminderNow.adding(minutes: -1) : nil)
}

/// A region monitor in memory, recording its calls.
final class FakeRegionMonitor: LocationRegionMonitor {
    struct State {
        var regions: [String: MonitoredRegion] = [:]
        var assumed: [String: RegionState?] = [:]
        var calls: [String] = []
    }

    let state = Mutex(State())

    var identifiers: [String] { state.withLock { $0.regions.keys.sorted() } }
    var calls: [String] { state.withLock { $0.calls } }
    func assumed(_ identifier: String) -> RegionState?? { state.withLock { $0.assumed[identifier] } }

    func monitoredRegions() async -> [MonitoredRegion] {
        state.withLock { $0.regions.values.sorted { $0.identifier < $1.identifier } }
    }

    func add(_ additions: [LocationRegionPlan.Addition]) async {
        state.withLock { state in
            state.calls.append("add \(additions.count)")
            for addition in additions {
                state.regions[addition.region.identifier] = addition.region
                state.assumed[addition.region.identifier] = addition.assumed
            }
        }
    }

    func remove(_ identifiers: [String]) async {
        state.withLock { state in
            state.calls.append("remove \(identifiers.count)")
            for identifier in identifiers { state.regions[identifier] = nil }
        }
    }
}

/// Records the posted notifications.
final class FakeLocationPoster: LocationNotificationPoster {
    let state = Mutex<(posted: [LocationNotificationRequest], removals: Int)>(([], 0))

    var posted: [LocationNotificationRequest] { state.withLock { $0.posted } }
    var removals: Int { state.withLock { $0.removals } }

    func post(_ request: LocationNotificationRequest) async {
        state.withLock { $0.posted.append(request) }
    }

    func removeAll() async {
        state.withLock { $0.removals += 1 }
    }
}

/// A position the test sets.
final class FakePositionSource: LocationPositionSource {
    let state = Mutex<(position: Coordinate?, follows: Bool)>((nil, false))

    init(_ position: Coordinate? = nil) {
        state.withLock { $0.position = position }
    }

    var follows: Bool { state.withLock { $0.follows } }

    func lastKnownPosition() async -> Coordinate? { state.withLock { $0.position } }
    func setFollowsSignificantChanges(_ follows: Bool) async { state.withLock { $0.follows = follows } }
}

/// The location permission with the answers to the system's two questions.
final class FakeLocationAuthorizer: LocationAuthorizer {
    struct State {
        var access: LocationAccess
        /// The answer to "While Using the App": allowed or not.
        var allowsWhenInUse: Bool
        /// The answer to the upgrade to "Always".
        var allowsAlways: Bool
        var requests: [String] = []
    }

    let state: Mutex<State>

    init(_ access: LocationAccess = .notDetermined, allowsWhenInUse: Bool = true, allowsAlways: Bool = true) {
        state = Mutex(State(access: access, allowsWhenInUse: allowsWhenInUse, allowsAlways: allowsAlways))
    }

    var requests: [String] { state.withLock { $0.requests } }

    func set(_ access: LocationAccess) { state.withLock { $0.access = access } }

    func access() async -> LocationAccess { state.withLock { $0.access } }

    func requestWhenInUse() async -> LocationAccess {
        state.withLock { state in
            state.requests.append("whenInUse")
            if state.access == .notDetermined { state.access = state.allowsWhenInUse ? .whenInUse : .denied }
            return state.access
        }
    }

    func requestAlways() async -> LocationAccess {
        state.withLock { state in
            state.requests.append("always")
            // iOS shows the upgrade question once.
            if state.access == .whenInUse, !state.requests.dropLast().contains("always"), state.allowsAlways {
                state.access = .always
            }
            return state.access
        }
    }
}
