import Foundation
import Testing

@testable import OpenTodoModel

/// The header of a JPEG that declares `width` × `height`: enough for the check, which
/// never decodes pixels.
private func jpeg(width: Int, height: Int, padding: Int = 0) -> Data {
    var bytes: [UInt8] = [0xFF, 0xD8]
    bytes += [0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
    bytes += [0xFF, 0xC0, 0x00, 0x11, 0x08]
    bytes += [UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF)]
    bytes += [3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1]
    bytes += [UInt8](repeating: 0, count: padding)
    bytes += [0xFF, 0xD9]
    return Data(bytes)
}

private func png(width: Int, height: Int) -> Data {
    var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
    bytes += Array("IHDR".utf8)
    for value in [width, height] {
        bytes += [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }
    bytes += [8, 6, 0, 0, 0, 0, 0, 0, 0]
    return Data(bytes)
}

@Suite("Profile pictures: what may be kept and decoded (issue #397)")
struct AvatarImageCheckTests {
    @Test("The server's 256×256 JPEG is accepted, with its content type and without one")
    func serverPicture() {
        let picture = jpeg(width: 256, height: 256)
        #expect(AvatarImageCheck.pixelSize(of: picture) == .init(width: 256, height: 256))
        #expect(AvatarImageCheck.accepts(picture, contentType: "image/jpeg"))
        #expect(AvatarImageCheck.accepts(picture, contentType: "Image/JPEG; q=1"))
        #expect(AvatarImageCheck.accepts(picture))
    }

    @Test("A PNG is accepted too")
    func pngPicture() {
        #expect(AvatarImageCheck.pixelSize(of: png(width: 64, height: 48)) == .init(width: 64, height: 48))
        #expect(AvatarImageCheck.accepts(png(width: 64, height: 48), contentType: "image/png"))
    }

    @Test("Anything that is not an image is refused: a page, JSON, an empty body, another content type")
    func notAnImage() {
        #expect(!AvatarImageCheck.accepts(Data("<html><body>Sign in</body></html>".utf8), contentType: "text/html"))
        #expect(!AvatarImageCheck.accepts(Data("<html><body>Sign in</body></html>".utf8)))
        #expect(!AvatarImageCheck.accepts(Data(#"{"error":{"code":"not_found"}}"#.utf8), contentType: "application/json"))
        #expect(!AvatarImageCheck.accepts(Data()))
        #expect(!AvatarImageCheck.accepts(Data("GIF89a".utf8), contentType: "image/gif"))
        // An image's bytes under a page's content type are not trusted either.
        #expect(!AvatarImageCheck.accepts(jpeg(width: 256, height: 256), contentType: "text/html"))
    }

    @Test("Oversized pictures are refused: too many pixels, too many bytes, no pixels")
    func oversized() {
        #expect(AvatarImageCheck.accepts(jpeg(width: 1_024, height: 1_024)))
        #expect(!AvatarImageCheck.accepts(jpeg(width: 1_025, height: 256)))
        #expect(!AvatarImageCheck.accepts(jpeg(width: 256, height: 20_000)))
        #expect(!AvatarImageCheck.accepts(png(width: 100_000, height: 100_000)))
        #expect(!AvatarImageCheck.accepts(jpeg(width: 0, height: 256)))
        #expect(!AvatarImageCheck.accepts(jpeg(width: 256, height: 256, padding: AvatarImageCheck.maximumBytes)))
    }

    @Test("A file cut off before its size, or with a broken header, is refused")
    func cutOff() {
        let picture = jpeg(width: 256, height: 256)
        #expect(!AvatarImageCheck.accepts(picture.prefix(10)))
        #expect(!AvatarImageCheck.accepts(picture.prefix(24)))
        #expect(!AvatarImageCheck.accepts(Data([0xFF, 0xD8, 0xFF, 0xD9])))
        #expect(!AvatarImageCheck.accepts(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x00, 0x00])))
        #expect(!AvatarImageCheck.accepts(png(width: 64, height: 64).prefix(20)))
    }
}

@Suite("Teams: members' roles and picture versions (issue #397)")
struct TeamAvatarTests {
    private let team = Team(
        me: "u-me",
        memberships: [
            ProjectMembership(
                projectID: "renovation", role: .editor, ownerID: "u-alex",
                members: [
                    ProjectMember(id: "u-alex", name: "Alex", role: .owner, avatarVersion: 3),
                    ProjectMember(id: "u-me", name: "Robin", role: .editor),
                    ProjectMember(id: "u-sam", name: "Sam", role: .viewer),
                ]),
            ProjectMembership(
                projectID: "calendar", role: .viewer, ownerID: "u-alex",
                members: [
                    ProjectMember(id: "u-alex", name: "Alex", role: .admin, avatarVersion: 3),
                    ProjectMember(id: "u-me", name: "Robin", role: .viewer),
                ]),
        ])

    @Test("A listed member's version; 0 for one without a picture; nil for an account no list names")
    func versions() {
        #expect(team.avatarVersion(of: "u-alex") == 3)
        #expect(team.avatarVersion(of: "u-sam") == 0)
        #expect(team.avatarVersion(of: "u-me") == 0)
        #expect(team.avatarVersion(of: "u-gone") == nil)
        #expect(Team(me: "u-me").avatarVersion(of: "u-me") == nil)
    }

    @Test("A role belongs to its project and is never taken from another one")
    func roles() {
        #expect(team.role(of: "u-alex", in: "renovation") == .owner)
        #expect(team.role(of: "u-alex", in: "calendar") == .admin)
        #expect(team.role(of: "u-sam", in: "calendar") == nil)
        #expect(team.role(of: "u-sam", in: nil) == nil)
        #expect(team.role(of: "u-me", in: "calendar") == .viewer)
    }

    @Test("A member is found in the task's project first, then in any shared project")
    func member() {
        #expect(team.member("u-alex", in: "calendar")?.role == .admin)
        #expect(team.member("u-sam", in: "calendar")?.name == "Sam")
        #expect(team.member("u-gone") == nil)
    }

    @Test("Memberships stored before pictures were known still decode")
    func decodesOlderStoredMembers() throws {
        let stored = Data(#"[{"projectID":"p","role":"editor","members":[{"id":"u-alex","name":"Alex","role":"owner"}]}]"#.utf8)
        let memberships = try JSONDecoder().decode([ProjectMembership].self, from: stored)
        #expect(memberships.first?.members.first?.avatarVersion == nil)
        #expect(memberships.first?.members.first?.name == "Alex")
    }
}
