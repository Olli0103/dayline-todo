import Foundation

// Adding and changing a task's location and its location reminders in this client (issue
// #93, part 2): the rules of the Where editor and the reminder form, pure and Linux-tested.
//
// Upstream OpenTodo v1.15.0, the web app the iPhone and Mac editors follow:
// - docs/locations-and-places.md, "Set a location": "type any name, such as *Garage* … and
//   choose **Use “Garage”** … It is kept even when it is not an address and the map search
//   finds nothing, with no pin; type an address and pick a result (when maps are on); type
//   coordinates such as `45.4642, 9.19` and choose **Use 45.4642, 9.19**; pick one of your
//   saved locations." "**Clear** removes the location. Every change is one edit that
//   **Undo** takes back, and it works offline except the address search."
// - web/src/lib/locations.ts: `makeLocation` (trimmed, bounded text; coordinates rounded to
//   six decimals "about 10 cm"), `parseCoordinates`, `formatCoordinates`, `locationLabel`
//   ("its name, else its address, else its coordinates"), `mapsPrefOn` ("anything but
//   "off" reads as on").
// - docs/location-reminders.md, "Add one": "**At a place** offers **When I arrive** and
//   **When I leave**. Pick the radius … 100, 150 (the default), 300, 500 m or 1 km, or
//   anything from 100 m to 5 km with the slider … Without a point on the map both are
//   greyed out, with **Add a location…** to set one."
// - web/src/lib/geofences.ts (`RADIUS_PRESETS`, `radiusOf`) and web/src/app/
//   LocationReminderEditor.tsx (slider `step={50}`); web/src/lib/reminders.ts
//   `updateReminder`: a change of the kind or the circle clears `dismissed_at` ("A moved
//   firing time, or another circle, fires again").

extension Coordinate {
    /// Rounded to six decimals, about 10 cm, as upstream stores a coordinate
    /// (web/src/lib/locations.ts v1.15.0, `round6`).
    public var rounded: Coordinate {
        Coordinate(latitude: Self.round6(latitude), longitude: Self.round6(longitude))
    }

    /// "45.4642, 9.19": the pair as people type it, six decimals at most, without trailing
    /// zeros and independent of the locale (upstream `formatCoordinates`).
    public var typedText: String {
        "\(Self.text(latitude)), \(Self.text(longitude))"
    }

    /// Reads typed coordinates: "45.4642, 9.19", "45.4642 9.19" or, with decimal commas,
    /// "45,4642; 9,19" (upstream `parseCoordinates`). `nil` when the text is not a pair in
    /// range. The result is rounded to six decimals.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pair = Self.pointPair(trimmed) ?? Self.commaPair(trimmed),
            let latitude = Double(pair.0), let longitude = Double(pair.1)
        else { return nil }
        let coordinate = Coordinate(latitude: latitude, longitude: longitude)
        guard coordinate.isValid else { return nil }
        self = coordinate.rounded
    }

    /// `-?\d{1,3}(\.\d+)?`, then a comma or white space (with white space around it),
    /// then the same.
    private static func pointPair(_ text: String) -> (String, String)? {
        let first = text.prefix { $0 == "-" || $0 == "." || ($0.isASCII && $0.isNumber) }
        var rest = text.dropFirst(first.count)
        let gap = rest.prefix { $0.isWhitespace }
        rest = rest.dropFirst(gap.count)
        if rest.first == "," {
            rest = rest.dropFirst().drop { $0.isWhitespace }
        } else if gap.isEmpty {
            return nil
        }
        guard isNumber(String(first), decimal: "."), isNumber(String(rest), decimal: ".") else { return nil }
        return (String(first), String(rest))
    }

    /// `-?\d{1,3}(,\d+)?`, a semicolon, then the same; the commas become points.
    private static func commaPair(_ text: String) -> (String, String)? {
        let halves = text.split(separator: ";", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        let first = halves[0].trimmingCharacters(in: .whitespaces)
        let second = halves[1].trimmingCharacters(in: .whitespaces)
        guard isNumber(first, decimal: ","), isNumber(second, decimal: ",") else { return nil }
        return (first.replacingOccurrences(of: ",", with: "."), second.replacingOccurrences(of: ",", with: "."))
    }

    /// An optional minus, one to three digits, then optionally `decimal` and digits.
    private static func isNumber(_ text: String, decimal: Character) -> Bool {
        var rest = Substring(text)
        if rest.first == "-" { rest = rest.dropFirst() }
        let integer = rest.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(integer.count) else { return false }
        rest = rest.dropFirst(integer.count)
        guard let first = rest.first else { return true }
        guard first == decimal else { return false }
        let fraction = rest.dropFirst()
        return !fraction.isEmpty && fraction.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func round6(_ value: Double) -> Double {
        (value * 1_000_000).rounded() / 1_000_000
    }

    private static func text(_ value: Double) -> String {
        var text = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), round6(value))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}

extension TaskLocation {
    /// The one line a location reads as: its name, else its address, else its coordinates
    /// (upstream `locationLabel`); `nil` for a value this client cannot read.
    public var label: String? {
        guard isReadable else { return nil }
        return name ?? address ?? coordinate?.typedText
    }

    /// A location the server accepts, built from what the user typed or picked: name and
    /// address trimmed, empty ones left out and cut to their limits (200 and 500
    /// characters, counted as UTF-16 code units like ``isValidForWriting``), the
    /// coordinate rounded to six decimals (upstream `makeLocation`). `nil` when nothing is
    /// left.
    public static func bounded(
        name: String? = nil, address: String? = nil, coordinate: Coordinate? = nil, placeID: PlaceID? = nil
    ) -> TaskLocation? {
        let location = TaskLocation(
            name: cut(name, to: nameLimit), address: cut(address, to: addressLimit),
            coordinate: coordinate.flatMap { $0.isValid ? $0.rounded : nil }, placeID: placeID)
        return location.hasContent ? location : nil
    }

    /// The text trimmed and cut to `limit` UTF-16 code units at a character boundary;
    /// `nil` when it is empty.
    static func cut(_ text: String?, to limit: Int) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.utf16.count > limit else { return trimmed }
        var result = ""
        var count = 0
        for character in trimmed {
            let length = String(character).utf16.count
            guard count + length <= limit else { break }
            result.append(character)
            count += length
        }
        let cut = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? nil : cut
    }
}

extension TaskItem {
    /// The location can be set, changed or cleared here: it is not encrypted or
    /// unreadable, and the account is not end-to-end encrypted (a plaintext location would
    /// be stored readable on the server). See ``unsupportedLocationChange(to:)``.
    public var canEditLocation: Bool {
        if let location, !location.isReadable { return false }
        return !(isTitleEncrypted || areNotesEncrypted)
    }
}

// MARK: - Place search

/// One result of the server's place search (`GET /api/v1/maps/search`, upstream docs/api.md
/// v1.15.0 "Maps": `{results: [{name, address, lat, lon}]}`).
public struct PlaceSearchResult: Hashable, Sendable, Identifiable {
    public var name: String
    public var address: String
    public var coordinate: Coordinate

    public init(name: String, address: String, coordinate: Coordinate) {
        self.name = name
        self.address = address
        self.coordinate = coordinate
    }

    /// Results are listed in the server's order; two with the same values are one.
    public var id: String { "\(name)|\(address)|\(coordinate.typedText)" }

    /// The task location a picked result sets: "the task's location has the result's name,
    /// address and coordinates" (openspec/specs/task-locations/spec.md v1.15.0, "Search an
    /// address"). `nil` when nothing of it is usable.
    public var location: TaskLocation? {
        TaskLocation.bounded(name: name, address: address, coordinate: coordinate)
    }
}

/// Why the place search found nothing to show.
public enum PlaceSearchError: Error, Hashable, Sendable {
    /// Maps are off: the server's owner turned them off (`404 maps_disabled`), or the user
    /// did in Settings › General on another device (`user_prefs.maps` = `"off"`).
    case mapsOff
    /// The server's map provider did not answer (`502 maps_unavailable`, or any other
    /// server error).
    case providerUnavailable
    /// Too many searches: "30 searches a minute per account" (`429 rate_limited`).
    case rateLimited
    /// The server could not be reached, or the request failed in the client's error
    /// taxonomy (offline, Cloudflare Access, …).
    case connection(AppError)
    /// This repository has no server to ask (fixtures without a search, tests).
    case unavailable
}

// MARK: - Location reminder form

/// The form of a location reminder: the direction and the radius (upstream
/// web/src/app/LocationReminderEditor.tsx v1.15.0). Builds the commands that add or change
/// the reminder.
public struct LocationReminderDraft: Hashable, Sendable {
    /// `arrive` or `leave`.
    public var kind: ReminderKind
    /// Metres, ``Reminder/radiusRange``.
    public private(set) var radiusMeters: Int

    /// "100, 150 (the default), 300, 500 m or 1 km" (docs/location-reminders.md).
    public static let presets = [100, 150, 300, 500, 1_000]
    /// The slider's step (web/src/app/LocationReminderEditor.tsx: `step={50}`).
    public static let sliderStep = 50

    /// A new reminder: `kind` with the default radius, 150 m.
    public init(kind: ReminderKind) {
        self.kind = kind.isLocation ? kind : .arrive
        radiusMeters = Reminder.defaultRadius
    }

    /// The form of an existing reminder: its direction and its radius within 100…5000 m,
    /// the default when it has none (upstream `radiusOf`).
    public init(editing reminder: Reminder) {
        if let current = reminder.kind, current.isLocation {
            kind = current
        } else {
            kind = .arrive
        }
        radiusMeters = reminder.radiusMeters.map(Self.clamped) ?? Reminder.defaultRadius
    }

    /// Sets the radius from a preset or the slider: a whole number of metres within
    /// 100…5000.
    public mutating func setRadius(_ meters: Int) {
        radiusMeters = Self.clamped(meters)
    }

    /// Sets the radius from the slider's value: the nearest step of 50 m within
    /// 100…5000.
    public mutating func setSliderValue(_ meters: Double) {
        guard meters.isFinite else { return }
        let step = Double(Self.sliderStep)
        setRadius(Int((meters / step).rounded() * step))
    }

    /// The command that adds this reminder to `task`.
    public func addCommand(to task: TaskItem, at now: Date, reminderID: ReminderID = .generate()) -> Command {
        .addLocationReminder(to: task, kind: kind, radiusMeters: radiusMeters, reminderID: reminderID, at: now)
    }

    /// The command that changes `reminder` to this form, or `nil` when nothing changes. A
    /// new direction or radius also arms a dismissed reminder again, as upstream's edit
    /// does ("A moved firing time, or another circle, fires again": `dismissed_at: null`).
    public func changeCommand(for reminder: Reminder, id: CommandID = .generate()) -> Command? {
        var edited = reminder
        edited.kind = kind
        edited.radiusMeters = radiusMeters
        guard edited.kind != reminder.kind || edited.radiusMeters != reminder.radiusMeters else { return nil }
        edited.dismissedAt = nil
        let changes = ReminderChanges(from: reminder, to: edited)
        return .updateReminder(id: id, taskID: reminder.taskID, reminderID: reminder.id, changes: changes)
    }

    private static func clamped(_ meters: Int) -> Int {
        min(Reminder.radiusRange.upperBound, max(Reminder.radiusRange.lowerBound, meters))
    }
}

/// Whether a task can be given a location reminder now (the "At a place" choices).
public enum LocationReminderAvailability: Hashable, Sendable {
    /// The task's location has a point: When I arrive and When I leave are offered.
    case available
    /// No location, or one without a point on the map: both are greyed out, with **Add a
    /// location…** (docs/location-reminders.md).
    case needsPoint
    /// The location cannot be read here (encrypted or unreadable).
    case locationNotReadable
    /// The task is completed or deleted: its reminders do not fire.
    case taskDone

    /// - Parameters:
    ///   - task: The task.
    ///   - places: The saved locations, for a linked location's current point.
    public init(task: TaskItem, places: [PlaceID: Place]) {
        if task.isCompleted || task.isDeleted {
            self = .taskDone
            return
        }
        guard let location = task.location else {
            self = .needsPoint
            return
        }
        let resolved = location.resolved(with: places)
        if !resolved.isReadable {
            self = .locationNotReadable
        } else {
            self = resolved.coordinate == nil ? .needsPoint : .available
        }
    }
}
