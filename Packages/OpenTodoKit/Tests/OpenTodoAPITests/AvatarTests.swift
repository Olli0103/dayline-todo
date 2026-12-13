import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

/// The header of a 256×256 JPEG: what ``AvatarImageCheck`` reads.
private let picture: Data = {
    var bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
    bytes += [0xFF, 0xC0, 0x00, 0x11, 0x08, 0x01, 0x00, 0x01, 0x00, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1, 0xFF, 0xD9]
    return Data(bytes)
}()

private func image(_ body: Data = picture, type: String = "image/jpeg") -> StubTransport.Handler {
    { request in HTTPResponse(statusCode: 200, headers: ["content-type": type], body: body, url: request.url) }
}

@Suite("Profile pictures: GET /api/v1/users/{id}/avatar and /api/v1/me/profile (issue #397)")
struct AvatarTests {
    @Test("The picture is asked from the configured server with the account's credentials")
    func request() async throws {
        let transport = StubTransport([image()])
        let data = try await makeClient(transport).avatar(of: "0190aaaa-bbbb-7ccc-8ddd-eeeeeeeeeeee", version: 4)
        #expect(data == picture)
        #expect(transport.requests.count == 1)
        let request = try #require(transport.requests.first)
        #expect(request.method == .get)
        #expect(Origin(request.url) == testServer.origin)
        #expect(request.url.path == "/api/v1/users/0190aaaa-bbbb-7ccc-8ddd-eeeeeeeeeeee/avatar")
        #expect(request.url.query == "v=4")
        #expect(request.headers["Authorization"] == "Bearer \(testToken.exposedValue)")
        #expect(request.headers["cf-access-token"] == testAccessJWT.exposedValue)
    }

    @Test("An ID cannot leave its path segment")
    func escapedID() async throws {
        let transport = StubTransport([image()])
        _ = try await makeClient(transport).avatar(of: "a/../../me?x=1#y", version: 1)
        let url = try #require(transport.requests.first?.url)
        #expect(url.absoluteString.hasSuffix("/api/v1/users/a%2F..%2F..%2Fme%3Fx=1%23y/avatar?v=1"))
        #expect(Origin(url) == testServer.origin)
    }

    @Test("404 means no picture: nil, not an error")
    func noPicture() async throws {
        let transport = StubTransport([Reply.openTodoError(404, "not_found")])
        #expect(try await makeClient(transport).avatar(of: "u-alex", version: 1) == nil)
        #expect(transport.requests.count == 1)
    }

    @Test("A 200 that is not an image is a contract failure: HTML, JSON, an oversized image")
    func notAnImage() async {
        let html = StubTransport([image(Data("<html>hello</html>".utf8), type: "text/html")])
        #expect(await caught { _ = try await makeClient(html).avatar(of: "u-alex", version: 1) } as? AppError == .contract())
        let json = StubTransport([Reply.json(200, #"{"ok":true}"#)])
        #expect(await caught { _ = try await makeClient(json).avatar(of: "u-alex", version: 1) } as? AppError == .contract())
        let mislabelled = StubTransport([image(Data("not an image".utf8))])
        #expect(
            await caught { _ = try await makeClient(mislabelled).avatar(of: "u-alex", version: 1) } as? AppError
                == .contract())
        var huge = picture
        huge.append(Data(count: AvatarImageCheck.maximumBytes))
        let oversized = StubTransport([image(huge)])
        #expect(
            await caught { _ = try await makeClient(oversized).avatar(of: "u-alex", version: 1) } as? AppError
                == .contract())
    }

    @Test("An Access login page answered with 200 is the Access gate, and the credentials do not count as accepted")
    func accessPage() async {
        let page = Data(#"<html><a href="https://team.cloudflareaccess.com/cdn-cgi/access/login">Sign in</a></html>"#.utf8)
        let transport = StubTransport([image(page, type: "text/html; charset=utf-8")])
        #expect(await caught { _ = try await makeClient(transport).avatar(of: "u-alex", version: 1) } as? AppError == .accessGate)
    }

    @Test("A redirect to another host is never followed: one request, to the server only")
    func redirectElsewhere() async {
        let transport = StubTransport([Reply.redirect(to: "https://pictures.example.net/u-alex.jpg"), image()])
        #expect(await caught { _ = try await makeClient(transport).avatar(of: "u-alex", version: 1) } as? AppError == .contract())
        #expect(transport.requests.count == 1)
        #expect(transport.requests.allSatisfy { Origin($0.url) == testServer.origin })
    }

    @Test("A redirect to the Access login is the Access gate, not followed")
    func redirectToAccess() async {
        let transport = StubTransport([
            Reply.redirect(to: "https://team.cloudflareaccess.com/cdn-cgi/access/login/opentodo.example.com"), image(),
        ])
        #expect(await caught { _ = try await makeClient(transport).avatar(of: "u-alex", version: 1) } as? AppError == .accessGate)
        #expect(transport.requests.count == 1)
    }

    @Test("A refusal other than 404 and a server error are thrown")
    func failures() async {
        let forbidden = StubTransport([Reply.openTodoError(403, "token_restricted")])
        #expect(await caught { _ = try await makeClient(forbidden).avatar(of: "u-alex", version: 1) } is OpenTodoRefusal)
        let revoked = StubTransport([Reply.openTodoError(401, "unauthorized")])
        #expect(await caught { _ = try await makeClient(revoked).avatar(of: "u-alex", version: 1) } as? AppError == .unauthorized)
    }

    @Test("The profile gives the own picture's version and nothing else")
    func profile() async throws {
        let transport = StubTransport([
            Reply.json(
                200,
                #"{"user":{"id":"u-me","email":"robin@example.com","name":"Robin","role":"member","createdAt":1},"#
                    + #""avatarVersion":2,"emailByLink":true,"emailVerified":true}"#),
            Reply.json(200, #"{"user":{"id":"u-me"},"avatarVersion":0}"#),
            Reply.json(200, #"{"user":{"id":"u-me"},"avatarVersion":"2"}"#),
        ])
        let client = makeClient(transport)
        #expect(try await client.profile() == ProfileResponse(avatarVersion: 2))
        #expect(try await client.profile().avatarVersion == 0)
        #expect(try await client.profile().avatarVersion == nil)
        #expect(transport.requests.map(\.url.path) == Array(repeating: "/api/v1/me/profile", count: 3))
        #expect(transport.requests.allSatisfy { Origin($0.url) == testServer.origin })
    }
}
