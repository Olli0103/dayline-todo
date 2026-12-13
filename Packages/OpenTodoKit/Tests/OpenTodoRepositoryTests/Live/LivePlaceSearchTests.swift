import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #93 (location reminders, part 2): the place search through the server's map
/// proxy, the user's maps switch, and what the editors write, against the fake server.
@Suite("LiveRepository: place search and location editing")
struct LivePlaceSearchTests {
    private static let results = """
        [{"name":"Post office","address":"1 Example Street, Sampletown","lat":0.0101,"lon":0.0202},\
        {"name":"Broken","address":"no point"},\
        {"name":"Far","address":"out of range","lat":95,"lon":0},\
        {"name":"Parcel locker","address":"12 Example Street, Sampletown","lat":0.0121,"lon":0.0242,"extra":1}]
        """

    @Test("The search sends q, lang and limit=5 and keeps the usable results in order")
    func search() async throws {
        let h = try await Harness()
        h.server.update { $0.places = Self.results }
        let found = try await h.repository.searchPlaces("Post office & co", language: "de")
        #expect(
            found == [
                PlaceSearchResult(
                    name: "Post office", address: "1 Example Street, Sampletown",
                    coordinate: Coordinate(latitude: 0.0101, longitude: 0.0202)),
                PlaceSearchResult(
                    name: "Parcel locker", address: "12 Example Street, Sampletown",
                    coordinate: Coordinate(latitude: 0.0121, longitude: 0.0242)),
            ])
        let sent = h.server.state.withLock { $0.placeSearches }
        #expect(sent == [["q": "Post office & co", "lang": "de", "limit": "5"]])
        #expect(h.server.requests == ["GET /api/v1/maps/search"], "nothing else is sent, no sync")
    }

    @Test(
        "Server answers become the editor's states",
        arguments: [
            (404, "maps_disabled", PlaceSearchError.mapsOff),
            (502, "maps_unavailable", .providerUnavailable),
            (429, "rate_limited", .rateLimited),
            (403, "insufficient_scope", .connection(.insufficientScope)),
            (400, "invalid_input", .unavailable),
        ])
    func errors(status: Int, code: String, expected: PlaceSearchError) async throws {
        let h = try await Harness()
        h.server.update { $0.placeSearchError = (status, code) }
        await #expect(throws: expected) {
            _ = try await h.repository.searchPlaces("Post", language: "en")
        }
        #expect(h.server.requests.count == 1, "a search is never retried")
    }

    @Test("Offline the search says it needs a connection")
    func offline() async throws {
        let h = try await Harness()
        h.server.update { $0.network = .offline }
        await #expect(throws: PlaceSearchError.connection(.offline)) {
            _ = try await h.repository.searchPlaces("Post", language: "en")
        }
    }

    @Test("With the user's maps switch off nothing is sent; anything but \"off\" is on", arguments: StoreKind.allCases)
    func mapsSwitch(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let stream = h.repository.showsMaps()
        #expect(await firstValue(from: stream) == true, "No value synced: on")

        h.server.write("user_prefs", "me", "maps", .string("off"), ts: 5)
        await h.repository.refresh()
        #expect(await firstValue(from: stream) { !$0 } != nil)
        let before = h.server.requests.count
        await #expect(throws: PlaceSearchError.mapsOff) {
            _ = try await h.repository.searchPlaces("Post", language: "en")
        }
        #expect(h.server.requests.count == before, "the search text never leaves the device")

        for (ts, value) in [(6, JSONValue.string("on")), (8, .string("")), (10, .null)] {
            h.server.write("user_prefs", "me", "maps", value, ts: Int64(ts))
            await h.repository.refresh()
            #expect(await firstValue(from: stream) { $0 } != nil, "\(value)")
            h.server.write("user_prefs", "me", "maps", .string("off"), ts: Int64(ts + 1))
            await h.repository.refresh()
            #expect(await firstValue(from: stream) { !$0 } != nil)
        }
        #expect(h.server.sentOps.isEmpty, "Reading the switch never writes it")
    }

    @Test("A picked result is one location op; an edited reminder also arms it again", arguments: StoreKind.allCases)
    func edits(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let task = TaskItem(id: "t", title: "Buy stamps", createdAt: Fixtures.referenceDate)
        h.server.seed(task)
        await h.repository.refresh()
        let stored = try #require(try await h.task("t"))
        let result = PlaceSearchResult(
            name: "Post office", address: "1 Example Street",
            coordinate: Coordinate(latitude: 0.0101, longitude: 0.0202))
        let set = try #require(Command.setLocation(stored, to: result.location, id: "c1"))
        try await h.repository.perform(set)
        let located = try #require(try await h.task("t"))
        let add = LocationReminderDraft(kind: .arrive).addCommand(to: located, at: h.clock.now, reminderID: "r")
        try await h.repository.perform(add)
        let added = try #require(try await h.store.write { try $0.reminder("r") })
        let dismiss = try #require(Command.dismissReminder(added, at: h.clock.now, id: "c3"))
        try await h.repository.perform(dismiss)
        let dismissed = try #require(try await h.store.write { try $0.reminder("r") })
        var draft = LocationReminderDraft(editing: dismissed)
        draft.kind = .leave
        draft.setRadius(500)
        let change = try #require(draft.changeCommand(for: dismissed, id: "c4"))
        try await h.repository.perform(change)
        await h.repository.flush()

        let location = try #require(h.server.entity("task", "t")?["location"])
        #expect(
            location
                == .object([
                    "name": .string("Post office"), "address": .string("1 Example Street"), "lat": .number(0.0101),
                    "lon": .number(0.0202),
                ]))
        let reminder = try #require(h.server.entity("reminder", "r"))
        #expect(reminder["kind"] == .string("leave"))
        #expect(reminder["radius_m"] == .number(500))
        #expect(reminder["dismissed_at"] == .null)
        #expect(reminder["fire_at"] == nil)
        #expect(try await h.repository.statusSnapshot().lastError == nil)
    }
}
