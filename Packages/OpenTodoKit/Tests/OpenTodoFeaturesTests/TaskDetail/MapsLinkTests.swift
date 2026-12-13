import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoModel

/// **Open in Maps** (issue #93): Apple Maps' link for a location with a point or an
/// address, with the location's name as the pin's label; none for a name alone.
@Suite("Open in Maps link")
struct MapsLinkTests {
    private func shown(_ location: TaskLocation) throws -> TaskDetailLocation {
        try #require(TaskDetailLocation(location))
    }

    @Test("A point and a name: maps://?ll=<lat>,<lon>&q=<name>")
    func pointAndName() throws {
        let location = try shown(
            TaskLocation(name: "Library", coordinate: Coordinate(latitude: 52.520008, longitude: 13.404954)))
        #expect(MapsLink.url(for: location)?.absoluteString == "maps://?ll=52.520008,13.404954&q=Library")
    }

    @Test("Small and negative coordinates are written as plain decimals")
    func plainDecimals() throws {
        let location = try shown(
            TaskLocation(name: "Sea", coordinate: Coordinate(latitude: 0.00001, longitude: -0.0606)))
        #expect(MapsLink.url(for: location)?.absoluteString == "maps://?ll=0.000010,-0.060600&q=Sea")
    }

    @Test("The name is percent-encoded, so & = + # and spaces can't cut the link short")
    func encodedName() throws {
        let location = try shown(
            TaskLocation(name: "Bäcker & Co = #1 + more", coordinate: Coordinate(latitude: 1, longitude: 2)))
        let url = try #require(MapsLink.url(for: location))
        #expect(url.absoluteString == "maps://?ll=1.000000,2.000000&q=B%C3%A4cker%20%26%20Co%20%3D%20%231%20%2B%20more")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.map(\.name) == ["ll", "q"])
        #expect(items?.last?.value == "Bäcker & Co = #1 + more")
    }

    @Test("An address without a name labels the pin with the address")
    func addressLabel() throws {
        let location = try shown(
            TaskLocation(address: "1 Example Street", coordinate: Coordinate(latitude: 0.0101, longitude: 0.0202)))
        #expect(MapsLink.url(for: location)?.absoluteString == "maps://?ll=0.010100,0.020200&q=1%20Example%20Street")
    }

    @Test("An address without a point opens Maps at the address, labelled with the name")
    func addressOnly() throws {
        let named = try shown(TaskLocation(name: "Post office", address: "1 Example Street"))
        #expect(MapsLink.url(for: named)?.absoluteString == "maps://?address=1%20Example%20Street&q=Post%20office")
        let unnamed = try shown(TaskLocation(address: "1 Example Street & Co"))
        let url = try #require(MapsLink.url(for: unnamed))
        #expect(url.absoluteString == "maps://?address=1%20Example%20Street%20%26%20Co", "No label: it is the address")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first?.value == "1 Example Street & Co")
    }

    @Test("A name alone gives no link: it is not a place Maps could show")
    func nameOnly() throws {
        #expect(MapsLink.url(for: try shown(TaskLocation(name: "Garage"))) == nil)
        #expect(MapsLink.url(for: try shown(TaskLocation(name: "Garage", address: "  "))) == nil, "A blank address")
    }

    @Test("The Where row offers it only for a readable location with a point")
    func whereRow() {
        let withPoint = TaskLocation(name: "Library", coordinate: Coordinate(latitude: 0.0505, longitude: 0.0606))
        var task = TaskItem(id: "t", title: "Return books", createdAt: Date(timeIntervalSince1970: 0))
        #expect(TaskDetailWhere(task: task, places: []).mapsURL == nil, "No location")
        task.location = withPoint
        #expect(TaskDetailWhere(task: task, places: []).mapsURL != nil)
        task.location = TaskLocation(name: "Town hall")
        #expect(TaskDetailWhere(task: task, places: []).mapsURL == nil, "A name only")
        task.location = TaskLocation(name: "Town hall", address: "1 Example Street")
        #expect(TaskDetailWhere(task: task, places: []).mapsURL != nil, "An address")
        task.location = .encrypted("enc:v1:abc")
        #expect(TaskDetailWhere(task: task, places: []).mapsURL == nil, "Encrypted")
    }
}
