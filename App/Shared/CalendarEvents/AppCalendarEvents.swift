import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import SwiftUI

/// The app's calendar events (issue #322; docs/architecture.md › Calendar events): one
/// ``CalendarEventsModel`` for the app's lifetime, on iPhone and Mac. The device's
/// calendars through EventKit in a live launch; in fixture launches (UI tests, Debug demos)
/// the invented calendars of `Fixtures.deviceCalendars`, so no test ever reads a real
/// calendar or meets the system's question. Off until the user turns it on, either way.
///
/// The root puts it into the environment (``EnvironmentValues/calendarEvents``); the lists
/// ask for their days, Settings binds to it.
@MainActor
enum AppCalendarEvents {
    static let shared: CalendarEventsModel = {
        let model = CalendarEventsModel(
            store: UserDefaultsCalendarEventsPreferencesStore(), source: source(for: AppLaunchMode.current))
        // Follows the device's changes (another app added an event, a calendar synced).
        Task { await model.run() }
        Task { await model.refresh() }
        return model
    }()

    private static func source(for mode: AppLaunchMode) -> any CalendarEventSource {
        guard mode == .live else {
            let language = FixtureScenario.uiLanguage
            return FixtureCalendarEventSource(
                calendars: Fixtures.deviceCalendars(language),
                events: Fixtures.calendarEvents(language, now: Date(), calendar: .current))
        }
        return EventKitCalendarSource()
    }

    /// The app became active: the access or the calendars may have changed in the system
    /// Settings or another app.
    static func scenePhaseChanged(_ phase: ScenePhase) {
        guard phase == .active else { return }
        Task { await shared.refresh() }
    }
}

extension EnvironmentValues {
    /// The calendar events Today and Upcoming show above their tasks (issue #322); `nil`
    /// shows none (previews). The app's root sets ``AppCalendarEvents/shared``, the
    /// snapshot tests a model on the invented calendars.
    @Entry var calendarEvents: CalendarEventsModel? = nil
}
