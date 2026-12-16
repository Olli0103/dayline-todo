import CoreGraphics
import SwiftUI
import Testing
@testable import OpenTodo

/// The account button's bitmap is drawn once per look, and again for everything that
/// changes how it looks.
@Suite("Account button bitmaps")
@MainActor
struct AvatarImageCacheTests {
    private static func bitmap() throws -> CGImage {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return try #require(context?.makeImage())
    }

    private func look(
        _ name: String? = "Ada", problem: Bool = false, _ change: (inout EnvironmentValues) -> Void = { _ in }
    ) -> AvatarImageCache.Look {
        var environment = EnvironmentValues()
        change(&environment)
        return AvatarImageCache.Look(name: name, hasSyncProblem: problem, in: environment)
    }

    @Test("The same look is drawn once")
    func drawnOnce() throws {
        let cache = AvatarImageCache()
        let image = try Self.bitmap()
        var drawings = 0
        for _ in 0..<5 {
            let result = cache.image(for: look(), picture: nil) {
                drawings += 1
                return image
            }
            #expect(result === image)
        }
        #expect(drawings == 1)
    }

    @Test("Account, sync problem, scheme, scale, text size, accent and picture each draw again")
    func drawnAgain() throws {
        let cache = AvatarImageCache(capacity: 20)
        let image = try Self.bitmap()
        let looks = [
            look(), look("Ben"), look(nil), look(problem: true), look { $0.colorScheme = .dark },
            look { $0.displayScale = 7 }, look { $0.dynamicTypeSize = .accessibility5 },
            look { $0.legibilityWeight = .bold }, look { $0.layoutDirection = .rightToLeft },
            look { $0.accentColorChoice = .allCases.first { $0 != .default }! },
        ]
        #expect(Set(looks).count == looks.count)
        var drawings = 0
        let draw: () -> CGImage? = {
            drawings += 1
            return image
        }
        for look in looks { _ = cache.image(for: look, picture: nil, render: draw) }
        #expect(drawings == looks.count)

        // A new picture of the same account, then the same one again.
        let picture = try Self.bitmap()
        _ = cache.image(for: look(), picture: picture, render: draw)
        _ = cache.image(for: look(), picture: picture, render: draw)
        _ = cache.image(for: look(), picture: try Self.bitmap(), render: draw)
        #expect(drawings == looks.count + 2)
    }

    @Test("Only the latest looks are kept, and a failed drawing is tried again")
    func limits() throws {
        let cache = AvatarImageCache(capacity: 2)
        let image = try Self.bitmap()
        var drawn: [String] = []
        func show(_ name: String) {
            _ = cache.image(for: look(name), picture: nil) {
                drawn.append(name)
                return image
            }
        }
        // "a" is used again before "c" needs room, so "b" goes.
        for name in ["a", "b", "a", "c", "a", "b"] { show(name) }
        #expect(drawn == ["a", "b", "c", "b"])

        #expect(cache.image(for: look("d"), picture: nil) { nil } == nil)
        #expect(cache.image(for: look("d"), picture: nil) { image } === image)
    }
}
