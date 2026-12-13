import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The Where editor of the task detail (issue #93), on iPhone and Mac: what the user can
/// pick as the task's location while typing in one field.
///
/// Upstream v1.15.0 (docs/locations-and-places.md, "Set a location"; openspec/specs/
/// task-locations/spec.md, "Setting a location"), in the order they are offered:
/// 1. **Use “Garage”**: the text typed, kept as a name "even when it is not an address and
///    the map search finds nothing, with no pin" (``typedName``). "The typed name SHALL be
///    the first choice, so confirming it keeps that name and does not wait for search."
/// 2. **Use 45.4642, 9.19**: typed coordinates (``typedCoordinate``); then no name is
///    offered and nothing is searched.
/// 3. The saved locations whose name or address contains the text (all of them while
///    nothing is typed; ``savedPlaces``). Picking one links the task to it.
/// 4. The server's place search (``phase``), "when maps are on" (three to 200 characters): the text goes to the
///    signed-in OpenTodo server, which asks its map provider (``Repository/searchPlaces(_:language:)``).
///    Never Apple's MapKit (owner decision on issue #93, 2026-12-08: "do not fall back to
///    MapKit"). The search starts once typing pauses (``delay``) and at three characters,
///    because the server allows "30 searches a minute per account".
///
/// Every choice is one undoable edit (``TaskDetailModel/setLocation(_:)``,
/// ``TaskDetailModel/linkPlace(_:)``) and works offline except the search.
///
/// Not offered (follow-ups): **Pick on the map** and a map, which need map tiles (the
/// server's tile routes or MapKit, owner decision pending); **Use my location**, which
/// would put the device's position into the task; **Save for reuse**, which writes a
/// `place` entity, a write this client does not make yet (docs/server-contract.md,
/// "Maps and place search").
@Observable
@MainActor
public final class LocationEditorModel {
    /// What the search part of the editor shows.
    public enum Phase: Hashable, Sendable {
        /// Nothing to search: less than three or more than 200 characters, coordinates, or
        /// maps off.
        case idle
        /// Waiting for the pause in typing, or for the server.
        case searching
        case results([PlaceSearchResult])
        case noResults
        case failed(PlaceSearchError)
    }

    /// The text in the field. Setting it starts a new search once typing pauses.
    public var query: String {
        get { storedQuery }
        set {
            guard newValue != storedQuery else { return }
            storedQuery = newValue
            scheduleSearch(waits: true)
        }
    }

    public private(set) var phase: Phase = .idle
    /// The user's maps switch (``Repository/showsMaps()``): off, nothing is searched and
    /// the editor says why.
    public private(set) var mapsOn = true
    /// The saved locations as the repository lists them.
    public private(set) var places: [Place] = []

    /// The interface language for the search results (`lang`), such as `en`.
    public let language: String
    /// How long typing must pause before the server is asked.
    public let delay: Duration

    @ObservationIgnored private var storedQuery = ""
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var pending: Task<Void, Never>?

    /// The fewest characters searched.
    public static let minimumQueryLength = 3
    /// The most characters searched: the server refuses a longer text ("q must be 1 to 200
    /// characters", upstream internal/maps/geocode.go `MaxQuery` v1.15.0, counted in Unicode
    /// scalars).
    public static let maximumQueryLength = 200
    /// The pause in typing before a search: longer than the list's local search (150 ms),
    /// because each search goes to the server and counts against its limit.
    public static let defaultDelay: Duration = .milliseconds(400)

    /// - Parameters:
    ///   - language: The interface language, such as `en` or `de`.
    ///   - sleep: Waits for `delay` (tests pass one they control).
    public init(
        repository: any Repository,
        language: String,
        delay: Duration = LocationEditorModel.defaultDelay,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.language = language
        self.delay = delay
        self.sleep = sleep
    }

    /// The query without surrounding white space.
    public var trimmedQuery: String {
        storedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The typed text as a name, for **Use “…”**: `nil` while nothing is typed or the text
    /// is coordinates.
    public var typedName: TaskLocation? {
        guard typedCoordinate == nil else { return nil }
        return TaskLocation.bounded(name: trimmedQuery)
    }

    /// The typed text read as coordinates, for **Use 45.4642, 9.19**.
    public var typedCoordinate: Coordinate? {
        Coordinate(parsing: trimmedQuery)
    }

    /// The saved locations offered: not deleted, readable (an encrypted one cannot be
    /// linked, ``UnsupportedWrite/placeNotReadable``), in list order, and while something
    /// is typed only those whose name or address contains it (ignoring case and
    /// diacritics).
    public var savedPlaces: [Place] {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let text = trimmedQuery
        return places.filter { !$0.isDeleted && $0.isReadable }.sortedForList().filter { place in
            text.isEmpty || place.name.range(of: text, options: options) != nil
                || place.address?.range(of: text, options: options) != nil
        }
    }

    /// The search runs for this text: maps on, three to 200 characters, not coordinates.
    public var searchesQuery: Bool {
        let text = trimmedQuery
        return mapsOn && text.count >= Self.minimumQueryLength
            && text.unicodeScalars.count <= Self.maximumQueryLength && typedCoordinate == nil
    }

    /// Searches the current text now, without waiting for the pause (the field's Return).
    public func submit() async {
        scheduleSearch(waits: false)
        await pending?.value
    }

    /// Follows the saved locations and the maps switch until the calling task is
    /// cancelled; cancels a search in progress at the end.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observePlaces() }
            group.addTask { await self.observeMaps() }
        }
        pending?.cancel()
        pending = nil
    }

    /// Waits for the search in progress, if any (the field's Return, tests).
    public func waitForSearch() async {
        await pending?.value
    }

    // MARK: - Private

    private func scheduleSearch(waits: Bool) {
        pending?.cancel()
        pending = nil
        guard searchesQuery else {
            phase = .idle
            return
        }
        let text = trimmedQuery
        phase = .searching
        pending = Task { [delay, sleep, repository, language] in
            if waits {
                do { try await sleep(delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let next: Phase
            do throws(PlaceSearchError) {
                let results = try await repository.searchPlaces(text, language: language)
                next = results.isEmpty ? .noResults : .results(results)
            } catch {
                next = .failed(error)
            }
            guard !Task.isCancelled, self.trimmedQuery == text else { return }
            self.phase = next
        }
    }

    private func observePlaces() async {
        for await places in repository.places() where places != self.places {
            self.places = places
        }
    }

    private func observeMaps() async {
        for await on in repository.showsMaps() where on != mapsOn {
            mapsOn = on
            scheduleSearch(waits: false)
        }
    }
}

/// The keys of the Where editor and the location reminders in the `TaskDetail` String
/// Catalog (App/iOS/TaskDetail/TaskDetail.xcstrings, shared by iPhone and Mac; issue #93),
/// listed so a Linux test can check that each has English and German text
/// (``TaskDetailRows/localizationKeys`` includes them). "Cancel", "When I arrive" and the
/// reminder states are the detail's own keys; "Remove Location" and "Arm Again" are
/// buttons and the Mac's undo action names.
public enum LocationEditorText {
    public static let localizationKeys: [String] = [
        // The Where row and editor
        "Where", "Encrypted", "Can't be read on this device", "Opens the location editor",
        "Name, address or coordinates", "Use “%@”", "Use %@", "Saved Locations", "Search Results", "Searching…",
        "No places found", "Location", "Remove Location", "Edit Location…", "Open in Maps",
        "Address search sends what you type to your OpenTodo server, which looks it up with its map provider. "
            + "Nothing goes to Apple, and your position is never sent.",
        "Address search is off for your account or server. Names, coordinates and saved locations still work.",
        "The map provider didn't answer. Try again later.",
        "Too many searches. Wait a minute and try again.",
        "Address search needs a connection to your server.",
        "Address search isn't available here.",
        // Location reminders
        "Location Reminders", "At a Place", "Opens the location reminders", "Add a Location…",
        "Add a location with a point on the map first.", "The location can't be read on this device.",
        "Reminders of a completed task don't fire.", "Fires on your iPhone",
        "Fires on this iPhone while Location Reminders is on in Settings › Notifications.",
        "Other reminders are changed in the OpenTodo web app.",
        "Arm Again", "Delete", "Edit…", "Remind Me", "Radius", "Radius Presets", "Save", "Add", "New Reminder",
        "Edit Reminder", "the task’s location",
        // Undo
        "Location changed", "Location removed", "Reminder added", "Reminder changed", "Reminder armed again",
        "Reminder removed", "Location Change", "Add Reminder", "Reminder Change", "Remove Reminder",
    ]
}
