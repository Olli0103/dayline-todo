import SwiftUI
import Testing
@testable import OpenTodo

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
@Suite("Task detail title wrapping", .serialized)
struct TaskDetailTitleWrapTests {
    @Test("A fresh field takes the last word that fits", arguments: ["en", "de"])
    func lateBreak(_ language: String) throws {
        let english = language == "en"
        let prefix = english ? "Ideas for" : "Zwei Angebote von"
        let word = english ? "the" : "Malern"
        let last = english ? "weekend" : "einholen"
        #if os(iOS)
        // The English case from the AX5 snapshot. Both possible last lines fit.
        let width: CGFloat = english ? 338 : 265
        #else
        let width: CGFloat = english ? 110 : 205
        #endif

        func render(_ text: String) throws -> Drawing {
            #if os(iOS)
            let field = TaskDetailTitleField(text: .constant(text), isFocused: false) { _ in }
            #else
            let field = TaskDetailTitleField(text: .constant(text))
            #endif
            let content = field
                .environment(\.locale, Locale(identifier: language))
                .dynamicTypeSize(english ? .accessibility5 : .large)
                .frame(width: width, height: 180, alignment: .topLeading)
            return try draw(content, size: CGSize(width: width, height: 180))
        }

        // Hard breaks provide a reference with this platform's font metrics.
        let lateDrawing = try render("\(prefix) \(word)\n\(last)")
        let pushedOutDrawing = try render("\(prefix)\n\(word) \(last)")
        let late = lateDrawing.pixels
        let pushedOut = pushedOutDrawing.pixels
        try #require(late != pushedOut, "The two line endings must draw different pixels")
        #if os(iOS)
        try #require(lateDrawing.ink.count == 2, "The late break draws two lines: \(lateDrawing.ink)")
        try #require(
            !sameLines(lateDrawing.ink, pushedOutDrawing.ink),
            "The two line endings must draw lines of different widths: \(lateDrawing.ink), \(pushedOutDrawing.ink)")
        #endif
        for attempt in 1...4 {
            let drawn = try render("\(prefix) \(word) \(last)")
            #if os(iOS)
            // Where the field's own text view broke the title.
            #expect(drawn.lines == ["\(prefix) \(word)", last], "\(language), attempt \(attempt)")
            #endif
            #if os(iOS)
            // Where the ink of each drawn line starts and ends, against the two references.
            // Not byte by byte: on Xcode Cloud the fourth German field differed from the
            // late break in 14688 of 771840 bytes while its text view had broken the
            // title at the same word (PR #369), so equal lines can draw unequal bytes.
            let layout =
                sameLines(drawn.ink, lateDrawing.ink)
                ? "late break" : sameLines(drawn.ink, pushedOutDrawing.ink) ? "word pushed down" : "neither reference"
            #else
            let layout =
                drawn.pixels == late ? "late break" : drawn.pixels == pushedOut ? "word pushed down" : "neither reference"
            #endif
            #expect(
                layout == "late break",
                """
                \(language), attempt \(attempt): lines \(drawn.lines), ink \(drawn.ink) (late break \(lateDrawing.ink), \
                pushed-down word \(pushedOutDrawing.ink)), \(differences(drawn.pixels, late)) bytes differ \
                from the late break and \(differences(drawn.pixels, pushedOut)) from the pushed-down word, of \(late.count)
                """)
        }
    }

    /// What a field drew, and on iPhone the lines of its text view and of its drawing.
    private struct Drawing {
        let pixels: Data
        let lines: [String]
        /// The first and last pixel column with text, for each drawn line from the top (iPhone).
        var ink: [ClosedRange<Int>] = []
    }

    /// Whether two drawings have the same lines: as many, each starting and ending within
    /// two pixels (one point) of the other's. A word that moves to another line changes a
    /// line's end by the word's width.
    private func sameLines(_ first: [ClosedRange<Int>], _ second: [ClosedRange<Int>]) -> Bool {
        first.count == second.count
            && zip(first, second).allSatisfy {
                abs($0.lowerBound - $1.lowerBound) <= 2 && abs($0.upperBound - $1.upperBound) <= 2
            }
    }

    private func differences(_ first: Data, _ second: Data) -> Int {
        guard first.count == second.count else { return max(first.count, second.count) }
        return zip(first, second).filter { $0.0 != $0.1 }.count
    }

    #if os(iOS)
    /// The image as tightly packed RGBA bytes in sRGB: the image's own buffer has unused
    /// bytes at the end of each row, and their content is not defined.
    private func rgba(of image: CGImage) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data)
        return Data(bytes: bytes, count: image.width * 4 * image.height)
    }

    /// The drawn lines of dark text on white: for each run of pixel rows with text, the
    /// first and last column with text. Up to three empty rows inside a line are part of it
    /// (below the dot of an i).
    private func inkLines(in rgba: Data, width: Int) -> [ClosedRange<Int>] {
        var lines: [(columns: ClosedRange<Int>, lastRow: Int)] = []
        rgba.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for row in 0..<(bytes.count / (width * 4)) {
                var first: Int?
                var last = 0
                for column in 0..<width {
                    let pixel = (row * width + column) * 4
                    // Darker than a mid grey.
                    if Int(bytes[pixel]) + Int(bytes[pixel + 1]) + Int(bytes[pixel + 2]) < 384 {
                        if first == nil { first = column }
                        last = column
                    }
                }
                guard let first else { continue }
                if let line = lines.last, row - line.lastRow <= 4 {
                    let columns = min(line.columns.lowerBound, first)...max(line.columns.upperBound, last)
                    lines[lines.count - 1] = (columns, row)
                } else {
                    lines.append((first...last, row))
                }
            }
        }
        return lines.map { $0.columns }
    }

    private func textView(in view: UIView) -> UITextView? {
        if let found = view as? UITextView { return found }
        for subview in view.subviews {
            if let found = textView(in: subview) { return found }
        }
        return nil
    }

    /// The lines the text view laid out, without the space or line break that ends them.
    private func lines(of view: UITextView) throws -> [String] {
        let manager = try #require(view.textLayoutManager, "The title field uses TextKit 2")
        manager.ensureLayout(for: manager.documentRange)
        var lines: [String] = []
        _ = manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) {
            fragment in
            for line in fragment.textLineFragments {
                let string = line.attributedString.string as NSString
                let range = NSIntersectionRange(line.characterRange, NSRange(location: 0, length: string.length))
                lines.append(string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return true
        }
        return lines.filter { !$0.isEmpty }
    }
    #endif

    private func draw(_ content: some View, size: CGSize) throws -> Drawing {
        let bounds = CGRect(origin: .zero, size: size)
        #if os(iOS)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window.frame = bounds
        // Dark text on the white the image is filled with, whatever the simulator is set to.
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let field = try #require(textView(in: host.view), "The title field holds a text view")
        field.layoutIfNeeded()
        let fieldLines = try lines(of: field)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        // The layers are drawn here, in this process: a capture of the window as the
        // display shows it (`drawHierarchy`) is not the same from one capture to the
        // next on every simulator, and these images are compared byte by byte.
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            UIColor.white.setFill()
            context.fill(bounds)
            host.view.layer.render(in: context.cgContext)
        }
        let cgImage = try #require(image.cgImage)
        let bytes = try rgba(of: cgImage)
        return Drawing(pixels: bytes, lines: fieldLines, ink: inkLines(in: bytes, width: cgImage.width))
        #else
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: bitmap)
        let pixels = Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        return Drawing(pixels: pixels, lines: [])
        #endif
    }
}
