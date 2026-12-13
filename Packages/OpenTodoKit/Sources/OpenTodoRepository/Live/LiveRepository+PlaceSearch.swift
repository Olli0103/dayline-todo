import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// Sends a place search to the server (issue #93): ``OpenTodoClient``.
protocol PlaceSearchTransport: Sendable {
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func searchPlaces(_ query: String, language: String) async throws -> [PlaceSearchResult]
}

extension OpenTodoClient: PlaceSearchTransport {}

/// The account's `user_prefs.maps` (issue #93), as ``LiveRepository`` reads it for
/// ``Repository/showsMaps()``.
///
/// Where it lives upstream (v1.15.0): a string field of the `user_prefs` row
/// (web/src/generated/opSchema.ts: `maps: ''`). The web app writes `"on"` or `"off"`
/// (`setMapsPref`) and reads "anything but "off"" as on (web/src/lib/locations.ts,
/// `mapsPrefOn`). This client reads it and never writes it.
enum MapsPreference {
    /// The register's field name.
    static let field = "maps"

    /// `false` only when the synced value is the string `"off"`; `true` without a value,
    /// for any other value, and when the store cannot be read.
    static func isOn(in store: any LocalStore) async -> Bool {
        guard
            let register = try? await store.write({ tx in
                try tx.fieldRegister(UserPreferences.entity, field: field)
            }),
            let text = try? JSONDecoder().decode(String.self, from: register.value)
        else { return true }
        return text != "off"
    }
}

extension LiveRepository {
    /// The synced `user_prefs.maps` (``MapsPreference``), re-read after every sync activity,
    /// without repeats.
    public nonisolated func showsMaps() -> AsyncStream<Bool> {
        preferenceSwitch { store in await MapsPreference.isOn(in: store) }
    }

    /// Searches through the server's map proxy (``OpenTodoClient/searchPlaces(_:language:)``).
    /// With the user's maps switch off nothing is sent (``PlaceSearchError/mapsOff``).
    ///
    /// Errors: `404 maps_disabled` (the server's owner turned maps off) →
    /// ``PlaceSearchError/mapsOff``; a server error such as `502 maps_unavailable` →
    /// ``PlaceSearchError/providerUnavailable``; `429` → ``PlaceSearchError/rateLimited``; any
    /// other failure of the taxonomy → ``PlaceSearchError/connection(_:)``; another refusal
    /// (a token that may not use maps, …) → ``PlaceSearchError/connection(_:)`` with
    /// ``AppError/insufficientScope`` for a scope problem, else ``PlaceSearchError/unavailable``.
    public func searchPlaces(_ query: String, language: String) async throws(PlaceSearchError)
        -> [PlaceSearchResult]
    {
        guard let placeSearch else { throw .unavailable }
        guard await MapsPreference.isOn(in: store) else { throw .mapsOff }
        do {
            return try await placeSearch.searchPlaces(query, language: language)
        } catch let refusal as OpenTodoRefusal {
            if refusal.code == .mapsDisabled { throw .mapsOff }
            if refusal.code == .insufficientScope || refusal.code == .tokenRestricted {
                throw .connection(.insufficientScope)
            }
            throw .unavailable
        } catch let error as AppError {
            switch error {
            case .server: throw .providerUnavailable
            case .rateLimited: throw .rateLimited
            default: throw .connection(error)
            }
        } catch is CancellationError {
            throw .connection(.offline)
        } catch {
            throw .connection(.contract())
        }
    }
}
