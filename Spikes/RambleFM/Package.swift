// swift-tools-version: 6.0
//
// RambleFM: WP-53 spike (issue #94). Runs invented Ramble utterances through Apple's
// on-device Foundation Models (guided generation + tool calling over fixture projects and
// labels) and scores the result. Not part of the app; nothing here ships.
//
// Run on a Mac with Apple Intelligence on (macOS 26 or later, Xcode 26 or later):
//
//     swift run --package-path Spikes/RambleFM -c release ramble-fm 2>&1 | tee ramble-fm.txt
//
// On Linux (or any platform without FoundationModels) the executable only checks the
// fixtures against the date resolver; `swift test --package-path Spikes/RambleFM` runs the
// same checks as tests. docs/ramble-options.md has the findings and the results table.

import PackageDescription

let package = Package(
    name: "RambleFM",
    platforms: [
        .macOS("26.0"),
        .iOS("26.0"),
    ],
    targets: [
        // Pure Swift, builds everywhere: fixtures, the when-phrase resolver, scoring.
        .target(name: "RambleCore"),
        // The harness. Its Foundation Models part is behind `#if canImport(FoundationModels)`.
        .executableTarget(name: "ramble-fm", dependencies: ["RambleCore"]),
        .testTarget(name: "RambleCoreTests", dependencies: ["RambleCore"]),
    ]
)
