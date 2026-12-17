import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// The smallest and the largest display the Watch app runs on (audit G-16): 40 mm (Apple
/// Watch SE) and 46 mm (Series 10 and later), in points.
enum WatchDisplay: String, CaseIterable {
    case small = "40mm"
    case large = "46mm"

    var size: CGSize {
        switch self {
        case .small: CGSize(width: 162, height: 197)
        case .large: CGSize(width: 208, height: 248)
        }
    }
}

/// watchOS has UIImage and ImageRenderer, but the library's UIImage strategy uses iOS view APIs.
@MainActor
func watchImage<Content: View>(on display: WatchDisplay) -> Snapshotting<Content, UIImage> {
    watchImage(size: display.size)
}

/// The same on a canvas of `size` points (the complications' gallery, audit G-20).
@MainActor
func watchImage<Content: View>(size: CGSize) -> Snapshotting<Content, UIImage> {
    Snapshotting(
        pathExtension: "png", diffing: watchImageDiff,
        asyncSnapshot: { view in
            Async { finish in
                let canvas =
                    view
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipped()
                    .background(.black)
                    .environment(\.colorScheme, .dark)
                    .environment(\.displayScale, 2)
                let renderer = ImageRenderer(content: canvas)
                renderer.proposedSize = ProposedViewSize(size)
                renderer.scale = 2
                renderer.isOpaque = true
                guard let image = renderer.uiImage, let cgImage = image.cgImage, let rgba = pixels(of: cgImage),
                    hasVisibleDetail(rgba), image.pngData() != nil
                else {
                    // Leave the expectation unfulfilled so verification fails before writing a reference.
                    Issue.record("ImageRenderer produced an empty or unreadable Watch screen")
                    return
                }
                finish(image)
            }
        })
}

private var watchImageDiff: Diffing<UIImage> {
    .diff(
        toData: { $0.pngData() ?? Data() }, fromData: { UIImage(data: $0, scale: 2) ?? UIImage() },
        diffV2: { old, new in
            if let lhs = old.cgImage, let rhs = new.cgImage,
                lhs.width == rhs.width, lhs.height == rhs.height,
                let reference = pixels(of: lhs), let current = pixels(of: rhs), reference == current
            {
                return nil
            }
            return (
                "The Watch image differs from its reference.",
                [
                    .data(old.pngData() ?? Data(), name: "reference.png"),
                    .data(new.pngData() ?? Data(), name: "failure.png"),
                ]
            )
        })
}

/// Compare decoded pixels in one colour space, independent of PNG compression and metadata.
private func pixels(of image: CGImage) -> Data? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let bytes = context.data
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: bytes, count: context.bytesPerRow * image.height)
}

/// An unsupported system view can render as just its background. Never record that as a baseline.
private func hasVisibleDetail(_ rgba: Data) -> Bool {
    guard rgba.count >= 4 else { return false }
    return stride(from: 4, to: rgba.count, by: 4).contains { offset in
        rgba[offset] != rgba[0] || rgba[offset + 1] != rgba[1] || rgba[offset + 2] != rgba[2]
    }
}
