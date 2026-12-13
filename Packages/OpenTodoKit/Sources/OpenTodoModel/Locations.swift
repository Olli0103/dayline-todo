import Foundation

// Where a task happens and the saved locations (WP-45, issue #92).
//
// Upstream OpenTodo v1.15.0:
// - docs/api.md, "Agent tokens": "A `location` is `{name?, address?, lat?, lon?,
//   place_id?}` with at least one key, or `null`; `{"place_id": "<id>"}` alone copies a
//   saved location". "`GET /api/v1/places` lists your saved locations (`{places:[{id,
//   name, address, geo:{lat, lon}, position, created_at}]}`) … saved locations are written
//   through sync."
// - docs/locations-and-places.md: "A task linked to a saved location follows it: rename
//   the location or move its pin, and every linked task shows the change. Delete it, and
//   the tasks keep the address they had." "Saved locations are yours alone; they are
//   never shared." "With end-to-end encryption, locations and saved locations are
//   encrypted like task titles."
// - docs/e2ee.md: task `location` is encrypted as "one ciphertext string like `origin`";
//   a saved location's "`name`, `address` and `geo` (the coordinates, one ciphertext
//   string)".
//
// docs/sync.md v1.15.0 lists neither the task's `location` field nor the saved location
// entity in its "Schema (v1)". The sync names used here come from the pinned OpenAPI
// schema (`Task.location`: "one whole-value register like origin") and upstream
// openspec/specs/task-locations/spec.md (v1.15.0): "a `place` entity with `name`
// (required, at most 200 characters), `address` (at most 500), a coordinate pair stored
// as one `geo` value, `position`, `created_at` and `deleted_at`". This client never writes
// a place, so a different shape only makes a place unreadable here, never a wrong write.

/// Phantom tag for ``PlaceID``.
public enum PlaceTag {}
/// Identifies a saved location (the sync entity `place`).
public typealias PlaceID = Identifier<PlaceTag>

/// A point on the map: latitude and longitude in degrees.
///
/// Upstream openspec/specs/task-locations/spec.md (v1.15.0), "Location validation":
/// "`lat` is a number from -90 to 90 and `lon` from -180 to 180, both present or both
/// absent".
public struct Coordinate: Hashable, Sendable, Codable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Finite and within -90…90 (latitude) and -180…180 (longitude).
    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    /// The wire object `{"lat": …, "lon": …}`, as a saved location's `geo`.
    var wire: RawJSON { .object(["lat": .number(latitude), "lon": .number(longitude)]) }

    /// `{lat, lon}` with two numbers in range and nothing else, or `nil`.
    init?(wire json: RawJSON) {
        guard case let .object(members) = json, Set(members.keys) == ["lat", "lon"],
            case let .number(lat)? = members["lat"], case let .number(lon)? = members["lon"]
        else { return nil }
        self.init(latitude: lat, longitude: lon)
        guard isValid else { return nil }
    }
}

/// A JSON value kept exactly as it came, for server values this client cannot read and
/// must never rewrite.
public indirect enum RawJSON: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([RawJSON])
    case object([String: RawJSON])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([RawJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: RawJSON].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

/// Where a task happens: the task's `location` (WP-45).
///
/// One whole value, as upstream openspec/specs/task-locations/spec.md (v1.15.0), "Task
/// location", requires: "one value `{name?, address?, lat?, lon?, place_id?}` … stored,
/// synced and converge by last-writer-wins as one whole value, like `due`". A free-text
/// name ("Garage"), an address, a coordinate, or a link to a saved location
/// (``placeID``) with a copy of its values.
///
/// **Encrypted and unreadable values.** On an end-to-end encrypted account the server
/// holds one ciphertext string (docs/e2ee.md: "`location` (the task's location, one
/// ciphertext string like `origin`)"), which this client cannot decrypt: such a location
/// is ``isEncrypted``, shown as encrypted, and never written back (#77 rule; changing it
/// is refused, ``UnsupportedWrite/encryptedValue``). A value that is neither a valid
/// location nor a ciphertext (a newer server's member, a broken value) is kept as it came
/// (``isReadable`` is `false`) and changing it is refused too
/// (``UnsupportedWrite/locationNotReadable``): an undo could not write it back.
///
/// `Codable` is the wire value: the object with the members that are set, or the
/// ciphertext string.
public struct TaskLocation: Hashable, Sendable, Codable {
    /// `name`: what the user calls the place ("Garage", "Post office"). Kept "even when
    /// it is not an address and the map search finds nothing, with no pin"
    /// (docs/locations-and-places.md).
    public var name: String?
    /// `address`: a postal address. "An address alone has no point"
    /// (docs/location-reminders.md).
    public var address: String?
    /// `lat` and `lon`: the point on the map.
    public var coordinate: Coordinate?
    /// `place_id`: the saved location this location links to. "A task linked to a saved
    /// location follows it … Delete it, and the tasks keep the address they had"
    /// (docs/locations-and-places.md): the other members are a copy of the place's values
    /// when it was linked.
    public var placeID: PlaceID?
    /// Set when the server's value could not be read: an encrypted value, or one this
    /// client does not understand. The other members are then `nil`.
    public private(set) var sealed: Sealed?

    /// A server value this client keeps without reading it.
    public enum Sealed: Hashable, Sendable {
        /// An end-to-end encrypted value (`enc:v1:…`).
        case encrypted(String)
        /// A value that is neither a valid location nor a ciphertext, as it came.
        case unreadable(RawJSON)
    }

    /// The most characters of ``name`` ("`name` is at most 200 … characters",
    /// openspec/specs/task-locations/spec.md v1.15.0, "Location validation").
    public static let nameLimit = 200
    /// The most characters of ``address`` ("`address` at most 500 characters", ibid.).
    public static let addressLimit = 500

    public init(name: String? = nil, address: String? = nil, coordinate: Coordinate? = nil, placeID: PlaceID? = nil) {
        self.name = name
        self.address = address
        self.coordinate = coordinate
        self.placeID = placeID
        self.sealed = nil
    }

    /// An encrypted location (the ciphertext as the server holds it).
    public static func encrypted(_ ciphertext: String) -> TaskLocation {
        var location = TaskLocation()
        location.sealed = .encrypted(ciphertext)
        return location
    }

    /// A value this client cannot read, kept as it came.
    public static func unreadable(_ value: RawJSON) -> TaskLocation {
        var location = TaskLocation()
        location.sealed = .unreadable(value)
        return location
    }

    /// A location typed by the user: trimmed name and address (empty ones left out) and a
    /// coordinate; `nil` when nothing is left.
    public static func typed(name: String? = nil, address: String? = nil, coordinate: Coordinate? = nil)
        -> TaskLocation?
    {
        let location = TaskLocation(name: trimmed(name), address: trimmed(address), coordinate: coordinate)
        return location.hasContent ? location : nil
    }

    /// A copy of a saved location's current values, linked to it: what "`{"place_id":
    /// "<id>"}` alone copies a saved location" (docs/api.md) writes on the device. `nil`
    /// when the place is deleted or its values cannot be read (encrypted or unreadable),
    /// because then there is nothing this client can copy.
    public init?(copying place: Place) {
        guard !place.isDeleted, place.isReadable else { return nil }
        self.init(
            name: Self.trimmed(place.name), address: Self.trimmed(place.address), coordinate: place.coordinate,
            placeID: place.id)
        guard hasContent else { return nil }
    }

    /// The value is an end-to-end encrypted ciphertext: show a placeholder ("A device
    /// that is locked shows *Encrypted* and no map", docs/locations-and-places.md).
    public var isEncrypted: Bool {
        if case .encrypted = sealed { return true }
        return false
    }

    /// The members could be read: neither encrypted nor unreadable.
    public var isReadable: Bool { sealed == nil }

    /// At least a name, an address or a coordinate.
    public var hasContent: Bool { name != nil || address != nil || coordinate != nil }

    /// `true` when upstream would accept this value as a new location: readable, with "at
    /// least one of `name`, `address` or a coordinate pair; `lat` is a number from -90 to
    /// 90 and `lon` from -180 to 180 … `name` is at most 200 and `address` at most 500
    /// characters; `place_id` is an id; and no other member is present"
    /// (openspec/specs/task-locations/spec.md v1.15.0, "Location validation"). Characters
    /// are counted as UTF-16 code units, the largest of the usual counts, so a value this
    /// accepts is never too long for the server, whichever count it uses (unknown).
    public var isValidForWriting: Bool {
        guard isReadable, hasContent else { return false }
        if let name, name.isEmpty || name.utf16.count > Self.nameLimit { return false }
        if let address, address.isEmpty || address.utf16.count > Self.addressLimit { return false }
        if let coordinate, !coordinate.isValid { return false }
        if let placeID, !placeID.isWellFormed { return false }
        return true
    }

    /// The location as it is shown: a linked saved location's current values while it
    /// exists, the location's own values otherwise. Upstream openspec/specs/task-locations/
    /// spec.md (v1.15.0): "A location with a `place_id` SHALL show the place's current
    /// name, address and position while the place exists, and its own members otherwise."
    /// A linked place whose values this client cannot read makes the result encrypted (or
    /// unreadable): its current values are unknown here.
    public func resolved(with places: [PlaceID: Place]) -> TaskLocation {
        guard isReadable, let placeID, let place = places[placeID], !place.isDeleted else { return self }
        guard place.isReadable else {
            // For display only: the result is never written.
            return place.isEncrypted ? .encrypted("") : .unreadable(.null)
        }
        return TaskLocation(
            name: Self.trimmed(place.name), address: Self.trimmed(place.address), coordinate: place.coordinate,
            placeID: placeID)
    }

    /// ``resolved(with:)`` with a list of places.
    public func resolved(with places: [Place]) -> TaskLocation {
        resolved(with: Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    // MARK: Wire

    /// The wire value: an object of the members that are set, the ciphertext string, or
    /// an unreadable value as it came.
    public var wire: RawJSON {
        switch sealed {
        case let .encrypted(ciphertext)?: return .string(ciphertext)
        case let .unreadable(value)?: return value
        case nil: break
        }
        var members: [String: RawJSON] = [:]
        if let name { members["name"] = .string(name) }
        if let address { members["address"] = .string(address) }
        if let coordinate {
            members["lat"] = .number(coordinate.latitude)
            members["lon"] = .number(coordinate.longitude)
        }
        if let placeID { members["place_id"] = .string(placeID.rawValue) }
        return .object(members)
    }

    /// The location a wire value stands for; `nil` for JSON `null` (no location). Never
    /// fails: what is not a valid location object is kept as encrypted or unreadable.
    public init?(wire json: RawJSON) {
        switch json {
        case .null:
            return nil
        case let .string(value):
            self = EncryptedValue.isEncrypted(value) ? .encrypted(value) : .unreadable(json)
        case let .object(members):
            self = Self.plain(members) ?? .unreadable(json)
        default:
            self = .unreadable(json)
        }
    }

    /// A stored value is read the way the server validated it: the known members with
    /// their types, a coordinate pair in range, at least one of name, address or
    /// coordinate. Lengths are not checked again (the server did).
    private static func plain(_ members: [String: RawJSON]) -> TaskLocation? {
        let known: Set<String> = ["name", "address", "lat", "lon", "place_id"]
        guard Set(members.keys).isSubset(of: known) else { return nil }
        var location = TaskLocation()
        for (key, value) in members {
            switch (key, value) {
            case let ("name", .string(text)): location.name = text
            case let ("address", .string(text)): location.address = text
            case let ("place_id", .string(text)): location.placeID = PlaceID(text)
            case ("lat", .number), ("lon", .number): break
            default: return nil
            }
        }
        switch (members["lat"], members["lon"]) {
        case let (.number(lat)?, .number(lon)?):
            let coordinate = Coordinate(latitude: lat, longitude: lon)
            guard coordinate.isValid else { return nil }
            location.coordinate = coordinate
        case (nil, nil):
            break
        default:
            return nil
        }
        return location.hasContent ? location : nil
    }

    public init(from decoder: any Decoder) throws {
        let json = try RawJSON(from: decoder)
        self = TaskLocation(wire: json) ?? .unreadable(json)
    }

    public func encode(to encoder: any Encoder) throws {
        try wire.encode(to: encoder)
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// A saved location's coordinates: the `geo` value of a `place`.
///
/// REST shows it as `geo:{lat, lon}` (docs/api.md); on an encrypted account it is "one
/// ciphertext string" (docs/e2ee.md). The sync value is read as the same `{lat, lon}`
/// object (openspec/specs/task-locations/spec.md: "a coordinate pair stored as one `geo`
/// value"); anything else is kept as unreadable.
public enum PlaceGeo: Hashable, Sendable, Codable {
    case coordinate(Coordinate)
    case encrypted(String)
    case unreadable(RawJSON)

    /// The geo a wire value stands for; `nil` for JSON `null` (no point).
    public init?(wire json: RawJSON) {
        switch json {
        case .null:
            return nil
        case let .string(value) where EncryptedValue.isEncrypted(value):
            self = .encrypted(value)
        default:
            self = Coordinate(wire: json).map(PlaceGeo.coordinate) ?? .unreadable(json)
        }
    }

    public var wire: RawJSON {
        switch self {
        case let .coordinate(coordinate): coordinate.wire
        case let .encrypted(ciphertext): .string(ciphertext)
        case let .unreadable(value): value
        }
    }

    public init(from decoder: any Decoder) throws {
        let json = try RawJSON(from: decoder)
        self = PlaceGeo(wire: json) ?? .unreadable(json)
    }

    public func encode(to encoder: any Encoder) throws {
        try wire.encode(to: encoder)
    }
}

/// A saved location (the sync entity `place`), read-only in this client (WP-45).
///
/// "**Save for reuse** keeps a task's location under a name such as *Office*" and
/// "Saved locations are yours alone; they are never shared" (docs/locations-and-places.md).
/// Fields: `name`, `address`, `geo`, `position`, `created_at`, `deleted_at` (see the
/// module notes in this file for where those names come from). Places are created, edited
/// and deleted by the official apps; this client only reads them and links tasks to them.
public struct Place: Identifiable, Hashable, Sendable, Codable {
    public var id: PlaceID
    /// `name`, or an `enc:v1:` ciphertext on an encrypted account.
    public var name: String
    /// `address`, or a ciphertext; `nil` when the place has none.
    public var address: String?
    /// `geo`: the point on the map, a ciphertext, or `nil` when the place has none.
    public var geo: PlaceGeo?
    /// `position`: places are listed by `(position, id)` ("lists your saved locations
    /// … in their order", openspec/specs/task-locations/spec.md, "Places page").
    public var position: Double
    /// `created_at`.
    public var createdAt: Date?
    /// `deleted_at`: deletes are tombstones; deleted places are not listed.
    public var deletedAt: Date?

    public init(
        id: PlaceID, name: String, address: String? = nil, geo: PlaceGeo? = nil, position: Double = 0,
        createdAt: Date? = nil, deletedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.geo = geo
        self.position = position
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    /// The point on the map, when it has one this client can read.
    public var coordinate: Coordinate? {
        if case let .coordinate(coordinate)? = geo { return coordinate }
        return nil
    }

    public var isDeleted: Bool { deletedAt != nil }

    /// Any of `name`, `address` or `geo` is end-to-end encrypted.
    public var isEncrypted: Bool {
        if case .encrypted? = geo { return true }
        return EncryptedValue.isEncrypted(name) || EncryptedValue.isEncrypted(address)
    }

    /// Every value can be read: nothing encrypted and the `geo` value understood.
    public var isReadable: Bool {
        if isEncrypted { return false }
        if case .unreadable? = geo { return false }
        return true
    }
}

extension Array where Element == Place {
    /// Saved-location order: `(position, id)` ascending.
    public func sortedForList() -> [Place] {
        sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }
}
