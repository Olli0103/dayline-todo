import Foundation
import OpenTodoModel

/// The answer of `GET /api/v1/maps/search` (issue #93): `{results: [{name, address, lat,
/// lon}]}` (upstream docs/api.md v1.15.0, "Maps"; pinned openapi.yaml `getMapsSearch`,
/// where all four members are required). A result that is not an object with a string name
/// and address and a coordinate pair in range is left out, so one odd result never hides
/// the others.
struct PlaceSearchAnswer: Decodable {
    var results: [PlaceSearchResult]

    private struct Wire: Decodable {
        var name: String?
        var address: String?
        var lat: Double?
        var lon: Double?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try? container.decodeIfPresent(String.self, forKey: .name)
            address = try? container.decodeIfPresent(String.self, forKey: .address)
            lat = try? container.decodeIfPresent(Double.self, forKey: .lat)
            lon = try? container.decodeIfPresent(Double.self, forKey: .lon)
        }

        private enum CodingKeys: String, CodingKey { case name, address, lat, lon }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let wire = try container.decode(LenientArray<Wire>.self, forKey: .results).elements
        results = wire.compactMap { item in
            guard let name = item.name, let address = item.address, let lat = item.lat, let lon = item.lon else {
                return nil
            }
            let coordinate = Coordinate(latitude: lat, longitude: lon)
            guard coordinate.isValid else { return nil }
            return PlaceSearchResult(name: name, address: address, coordinate: coordinate)
        }
    }

    private enum CodingKeys: String, CodingKey { case results }

    /// An array whose elements that fail to decode are skipped.
    private struct LenientArray<Element: Decodable>: Decodable {
        var elements: [Element] = []

        init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            while !container.isAtEnd {
                if let element = try? container.decode(Element.self) {
                    elements.append(element)
                } else {
                    _ = try? container.decode(Skipped.self)
                }
            }
        }

        private struct Skipped: Decodable {}
    }
}

extension OpenTodoClient {
    /// The most results one search asks for: upstream's web app asks for 5, the route
    /// allows 1–10 (docs/api.md v1.15.0, "Maps": "`?q=…&lang=en&limit=5` (1–10)").
    public static let placeSearchLimit = 5

    /// `GET /api/v1/maps/search?q=…&lang=…&limit=5`: places matching `query`, found by the
    /// server's map provider (Photon by default) through the server, which "forwards no
    /// cookie, account information or client address" (openspec/specs/task-locations/
    /// spec.md v1.15.0, "Map proxy"). Needs a `full` token. Not retried: typing asks
    /// again, and the route allows "30 searches a minute per account".
    ///
    /// - Parameters:
    ///   - query: What the user typed, sent as it is.
    ///   - language: The interface language for the results (`lang`), such as `en`.
    /// - Throws: ``OpenTodoRefusal`` `maps_disabled` (404) while the server's owner has maps
    ///   off; ``AppError/server(statusCode:)`` for `502 maps_unavailable` (the provider did
    ///   not answer); ``AppError/rateLimited(retryAfter:)``; the rest of the taxonomy.
    public func searchPlaces(_ query: String, language: String) async throws -> [PlaceSearchResult] {
        let items = [
            QueryItem("q", query), QueryItem("lang", language), QueryItem("limit", String(Self.placeSearchLimit)),
        ]
        return try await send(
            Endpoint(method: .get, path: "/api/v1/maps/search", query: items, safeToRetry: false) { response in
                do {
                    return try JSONDecoder().decode(PlaceSearchAnswer.self, from: response.body).results
                } catch {
                    throw AppError.contract()
                }
            })
    }
}

extension OpenTodoErrorCode {
    /// `404 maps_disabled`: "the map routes while the owner has maps off" (docs/api.md
    /// v1.15.0, "Error codes").
    public static let mapsDisabled: Self = "maps_disabled"
    /// `502 maps_unavailable`: "the map provider did not answer". A 5xx with OpenTodo's
    /// envelope is classified as ``AppError/server(statusCode:)``, so this code is not
    /// seen by callers; listed for completeness.
    public static let mapsUnavailable: Self = "maps_unavailable"
}
