import Foundation
import OpenTodoModel

/// The part of `GET /api/v1/me/profile` the client uses (issue #397): the version of the
/// signed-in account's profile picture. "`avatarVersion` is 0 without a picture" (upstream
/// docs/api.md v1.15.0, "Profile"; internal/auth/profile.go, `ProfileInfo`). The account's
/// e-mail address and every other field of the answer are never decoded.
public struct ProfileResponse: Sendable, Hashable, Decodable {
    /// The picture's version, `0` without a picture; `nil` when the answer has none (a
    /// server before profiles).
    public var avatarVersion: Int?

    public init(avatarVersion: Int? = nil) {
        self.avatarVersion = avatarVersion
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        avatarVersion = try? container.decodeIfPresent(Int.self, forKey: .avatarVersion)
    }

    private enum CodingKeys: String, CodingKey { case avatarVersion }
}

extension OpenTodoClient {
    /// `GET /api/v1/me/profile`: the signed-in account's profile, of which the client reads
    /// the picture's version (``ProfileResponse``). `GET /api/v1/me` does not carry it.
    /// Not repeated after a failure: the caller asks again later.
    public func profile() async throws -> ProfileResponse {
        try await send(
            Endpoint(method: .get, path: "/api/v1/me/profile", safeToRetry: false) { response in
                do {
                    return try JSONDecoder().decode(ProfileResponse.self, from: response.body)
                } catch {
                    throw AppError.contract()
                }
            })
    }

    /// `GET /api/v1/users/{id}/avatar?v=<version>`: the profile picture of the account
    /// itself or of someone it shares a project with (issue #397), as the bytes the server
    /// sent, or `nil` when there is none.
    ///
    /// The server answers `200` with `Content-Type: image/jpeg` (a 256×256 JPEG), and `404
    /// not_found` "for anyone else and for no picture" (upstream docs/api.md v1.15.0,
    /// "Profile"; internal/httpapi/avatars.go, `handleGetAvatar`). The route needs the same
    /// credentials as the rest of the API, so the request is sent like every other one: to
    /// the configured server only, with the token and the Cloudflare Access credential, and
    /// a redirect to another origin is never followed (``ResponseClassifier``).
    ///
    /// Not repeated after a failure: a picture is decoration, and the caller asks again
    /// later. The bytes are not trusted: an answer that is not an acceptable image
    /// (``AvatarImageCheck``: an Access login page with `200`, an oversized or cut-off
    /// file) is a contract failure.
    /// - Throws: ``AppError`` (also `contract` for a `200` that is no picture),
    ///   ``OpenTodoRefusal`` for another refusal than `404`, `CancellationError`.
    public func avatar(of user: UserID, version: Int) async throws -> Data? {
        let path = "/api/v1/users/" + Self.pathSegment(user.rawValue) + "/avatar"
        let endpoint = Endpoint<Data>(
            method: .get, path: path, query: [QueryItem("v", String(version))], safeToRetry: false,
            expectsJSON: false
        ) { response in
            guard AvatarImageCheck.accepts(response.body, contentType: response.headers["Content-Type"]) else {
                throw AppError.contract()
            }
            return response.body
        }
        do {
            return try await send(endpoint)
        } catch let refusal as OpenTodoRefusal where refusal.statusCode == 404 {
            return nil
        }
    }
}
