// Snapshot tests of ProjectColorDot (WP-29): light and dark × default and AX5 text ×
// standard and increased contrast, with Reduce Transparency on (transparency does not
// change a dot), plus German at the extremes. Same pinned simulator and recording rules
// as ComponentSnapshotTests.swift (docs/workflow.md, "Snapshot tests").
//
// iOS simulator only. On Linux and macOS this file compiles to nothing.

#if os(iOS)
import OpenTodoFixtures
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
@testable import OpenTodoDesignSystem

@MainActor
@Suite("ProjectColorDot snapshots", .serialized)
struct ProjectColorDotSnapshotTests {
    // `nonisolated`: `@Test(arguments:)` reads these outside the main actor.
    nonisolated static let variants = PreviewVariant.all.filter(\.reduceTransparency)

    @Test("ProjectColorDot", arguments: variants)
    func projectColorDot(_ variant: PreviewVariant) {
        snapshot(ProjectColorDotGallery(), variant)
    }

    @Test("ProjectColorDot in German", arguments: PreviewVariant.extremes)
    func projectColorDotGerman(_ variant: PreviewVariant) {
        snapshot(ProjectColorDotGallery(language: .german), variant, suffix: "de")
    }

    private func snapshot(
        _ view: some View,
        _ variant: PreviewVariant,
        suffix: String? = nil,
        fileID: StaticString = #fileID,
        filePath: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line,
        column: UInt = #column
    ) {
        // As in ComponentSnapshotTests: a fixed width, the height the content needs.
        let content = view
            .padding()
            .frame(width: Gallery.width)
            .fixedSize(horizontal: false, vertical: true)
            .previewVariant(variant)
        let name = [variant.description, suffix].compactMap { $0 }.joined(separator: "-")
        assertSnapshot(
            of: content,
            as: .image(layout: .sizeThatFits, traits: variant.traits),
            named: name,
            fileID: fileID,
            file: filePath,
            testName: testName,
            line: line,
            column: column
        )
    }
}
#endif
