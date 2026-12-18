#if os(iOS)
import CoreLocation
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import UIKit
import UserNotifications

// The iPhone's side of location reminders (WP-46, issue #93; docs/architecture.md ›
// Location reminders): Core Location's region monitor (`CLMonitor` with one
// `CircularGeographicCondition` per reminder), the location permission and significant
// position changes (`CLLocationManager`), and the notifications they post. The rules are in
// `OpenTodoFeatures/Reminders` (``LocationReminderCoordinator``).
//
// Privacy: the position is passed to the coordinator in memory, for picking the nearest
// places. Nothing here stores, logs or sends it.

/// The region monitor on `CLMonitor`. Its circles are kept by the system across launches;
/// when one is crossed while the app is not running, iOS launches it in the background and
/// the monitor of the same name reports the event (``startEvents(_:)``, called at launch).
final class CoreLocationRegionMonitor: LocationRegionMonitor, Sendable {
    /// The monitor's name; the system keeps its circles under it.
    static let name = "OpenTodoLocationReminders"

    private let monitor: Task<CLMonitor, Never>

    init() {
        monitor = Task { await CLMonitor(Self.name) }
    }

    /// Reports every change of side to `handle`, for as long as the app runs.
    func startEvents(_ handle: @escaping @Sendable (LocationRegionEvent) async -> Void) {
        let monitor = monitor
        Task {
            let events = await monitor.value.events
            do {
                for try await event in events {
                    await handle(
                        LocationRegionEvent(
                            identifier: event.identifier, state: Self.state(event.state), date: event.date))
                }
            } catch {
                // The monitor ended its events (it was dropped); the next launch starts again.
            }
        }
    }

    func monitoredRegions() async -> [MonitoredRegion] {
        let monitor = await monitor.value
        var regions: [MonitoredRegion] = []
        for identifier in await monitor.identifiers {
            if let circle = await monitor.record(for: identifier)?.condition
                as? CLMonitor.CircularGeographicCondition
            {
                regions.append(
                    MonitoredRegion(
                        identifier: identifier,
                        center: Coordinate(latitude: circle.center.latitude, longitude: circle.center.longitude),
                        radiusMeters: circle.radius))
            } else {
                // Not a circle of this client's: a centre that matches nothing, so the plan
                // replaces or removes it.
                regions.append(
                    MonitoredRegion(
                        identifier: identifier, center: Coordinate(latitude: .nan, longitude: .nan), radiusMeters: 0))
            }
        }
        return regions
    }

    func add(_ additions: [LocationRegionPlan.Addition]) async {
        let monitor = await monitor.value
        for addition in additions {
            let condition = CLMonitor.CircularGeographicCondition(
                center: CLLocationCoordinate2D(
                    latitude: addition.region.center.latitude, longitude: addition.region.center.longitude),
                radius: addition.region.radiusMeters)
            await monitor.add(condition, identifier: addition.region.identifier, assuming: Self.state(addition.assumed))
        }
    }

    func remove(_ identifiers: [String]) async {
        let monitor = await monitor.value
        for identifier in identifiers {
            await monitor.remove(identifier)
        }
    }

    private static func state(_ state: CLMonitor.Event.State) -> RegionState? {
        if state == .satisfied { return .inside }
        if state == .unsatisfied { return .outside }
        return nil
    }

    private static func state(_ state: RegionState?) -> CLMonitor.Event.State {
        switch state {
        case .inside?: .satisfied
        case .outside?: .unsatisfied
        case nil: .unknown
        }
    }
}

/// The location permission and the significant position changes, on `CLLocationManager`.
@MainActor
final class CoreLocationAccess: NSObject, CLLocationManagerDelegate, LocationAuthorizer, LocationPositionSource {
    /// Called with each significant change of position (in memory only).
    var onPosition: (@MainActor (Coordinate) -> Void)?

    private let manager = CLLocationManager()
    private var followsSignificantChanges = false

    override init() {
        super.init()
        manager.delegate = self
    }

    // The protocols' requirements are nonisolated; each hops to the main actor, where the
    // location manager lives.

    nonisolated func access() async -> LocationAccess {
        await currentAccess()
    }

    nonisolated func requestWhenInUse() async -> LocationAccess {
        await askWhenInUse()
    }

    nonisolated func requestAlways() async -> LocationAccess {
        await askAlways()
    }

    nonisolated func lastKnownPosition() async -> Coordinate? {
        await knownPosition()
    }

    nonisolated func setFollowsSignificantChanges(_ follows: Bool) async {
        await follow(significantChanges: follows)
    }

    private func currentAccess() -> LocationAccess {
        Self.locationAccess(manager.authorizationStatus)
    }

    private func askWhenInUse() async -> LocationAccess {
        let before = manager.authorizationStatus
        guard before == .notDetermined else { return Self.locationAccess(before) }
        manager.requestWhenInUseAuthorization()
        await waitForAnswer(from: before)
        return Self.locationAccess(manager.authorizationStatus)
    }

    private func askAlways() async -> LocationAccess {
        let before = manager.authorizationStatus
        guard before == .authorizedWhenInUse || before == .notDetermined else { return Self.locationAccess(before) }
        manager.requestAlwaysAuthorization()
        await waitForAnswer(from: before)
        return Self.locationAccess(manager.authorizationStatus)
    }

    private func knownPosition() -> Coordinate? {
        guard manager.authorizationStatus == .authorizedAlways, let location = manager.location else { return nil }
        return Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    private func follow(significantChanges follows: Bool) {
        guard follows != followsSignificantChanges else { return }
        guard !follows || CLLocationManager.significantLocationChangeMonitoringAvailable() else { return }
        followsSignificantChanges = follows
        if follows {
            manager.startMonitoringSignificantLocationChanges()
        } else {
            manager.stopMonitoringSignificantLocationChanges()
        }
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let coordinate = Coordinate(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
        Task { @MainActor [weak self] in self?.onPosition?(coordinate) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // Nothing to do: the next significant change tries again. The error is not logged
        // (it can carry no position, but nothing about location is logged at all).
    }

    // MARK: Private

    /// Waits until the user answered the system's question: the permission changed, or
    /// the app is active again after the question covered it. When iOS shows no question
    /// (it asks for "Always" only once), it returns after a moment.
    private func waitForAnswer(from before: CLAuthorizationStatus) async {
        let start = Date()
        var wasCovered = false
        while Date().timeIntervalSince(start) < 300 {
            try? await Task.sleep(for: .milliseconds(200))
            if manager.authorizationStatus != before { return }
            if UIApplication.shared.applicationState != .active {
                wasCovered = true
            } else if wasCovered || Date().timeIntervalSince(start) > 1.5 {
                return
            }
        }
    }

    private static func locationAccess(_ status: CLAuthorizationStatus) -> LocationAccess {
        switch status {
        case .notDetermined: .notDetermined
        case .authorizedWhenInUse: .whenInUse
        case .authorizedAlways: .always
        case .restricted: .restricted
        case .denied: .denied
        @unknown default: .denied
        }
    }
}

/// Posts location notifications at once, with the category that offers Done and Dismiss, or
/// with the one that offers Open and Dismiss when Done could do nothing
/// (``LocationNotificationRequest/category``, issues #240 and #243).
struct UserNotificationLocationPoster: LocationNotificationPoster, @unchecked Sendable {
    // UNUserNotificationCenter is thread-safe; it is not marked Sendable.
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func post(_ request: LocationNotificationRequest) async {
        let content = UNMutableNotificationContent()
        content.title = request.title ?? String(localized: "Dayline reminder", table: "Reminders")
        content.body = Self.body(request)
        content.sound = .default
        content.categoryIdentifier = request.category.identifier
        content.userInfo = request.userInfo
        // No trigger: shown now.
        try? await center.add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
    }

    func removeAll() async {
        let delivered = await center.deliveredNotifications().map(\.request.identifier)
            .filter(LocationNotificationRequest.isLocationIdentifier)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }

    /// "Arriving at Post office" (upstream's wording for the reminder), or without the place
    /// when titles are off.
    static func body(_ request: LocationNotificationRequest) -> String {
        switch (request.direction, request.placeName) {
        case let (.arrive, place?): String(localized: "Arriving at \(place)", table: "LocationReminders")
        case let (.leave, place?): String(localized: "Leaving \(place)", table: "LocationReminders")
        case (.arrive, nil): String(localized: "Arriving at a place", table: "LocationReminders")
        case (.leave, nil): String(localized: "Leaving a place", table: "LocationReminders")
        }
    }

    /// A location category (``AppNotificationCategory/location``: Done and Dismiss, or
    /// ``AppNotificationCategory/locationWithoutDone``: Open and Dismiss) with the buttons
    /// ``AppNotificationCategory/actionIdentifiers`` names. Registered at launch together
    /// with the time reminders' categories (``UserNotificationReminderCenter/registerCategories(on:)``).
    static func category(_ category: AppNotificationCategory) -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: category.identifier, actions: category.actionIdentifiers.compactMap(action),
            intentIdentifiers: [], options: [])
    }

    /// Done and Dismiss are the same buttons in either category, so a Dismiss reaches
    /// ``LocationReminderCoordinator/perform(_:reminderID:taskID:occurrence:)`` the same
    /// way; Open is the time reminders' button.
    ///
    /// Done and Dismiss change the user's data (Done completes the task, Dismiss turns the
    /// reminder off on every device), so a locked device asks for Face ID or the passcode
    /// first, as for Complete on a time reminder (December 2026 audit, D-10). Neither
    /// brings the app to the front.
    private static func action(_ identifier: String) -> UNNotificationAction? {
        switch identifier {
        case LocationNotificationRequest.Action.done.rawValue:
            UNNotificationAction(
                identifier: identifier, title: String(localized: "Done", table: "LocationReminders"),
                options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        case LocationNotificationRequest.Action.dismiss.rawValue:
            UNNotificationAction(
                identifier: identifier, title: String(localized: "Dismiss", table: "LocationReminders"),
                options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "bell.slash"))
        case ReminderNotificationAction.open.rawValue:
            UserNotificationReminderCenter.action(.open)
        default:
            nil
        }
    }
}
#endif
