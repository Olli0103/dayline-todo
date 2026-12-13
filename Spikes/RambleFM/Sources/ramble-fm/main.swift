// ramble-fm: WP-53 spike harness (issue #94). See Package.swift for how to run it.
//
//     swift run --package-path Spikes/RambleFM -c release ramble-fm [--only <id-prefix>]
//         [--variant inline-span|phrase-span|phrase|inline|notools|iso|all|<comma-separated list>]
//
// Prints the device and model facts, every utterance with its proposals and findings, and
// one results row per variant. Fixtures are invented; nothing leaves the Mac.
// Variants: phrase (tools look up names; the model copies when-words), phrase-span (like phrase,
// but the model copies each task's source words and the client reads date and priority from
// them), inline (no tools; the existing names are listed in the instructions), inline-span (inline
// names and source spans, no tools), notools (the model copies when, project and label words; the
// client resolves them), iso (the model computes dates; comparison only).
// Default: inline-span, phrase-span. "all" runs all six.
// The tool variants (phrase, phrase-span, iso) have a budget of 4 lookups per request, and after
// a tool loop one retry without tools.

import Foundation
import RambleCore

var only: String?
var variant = "inline-span,phrase-span"
var args = CommandLine.arguments.dropFirst()
while let a = args.popFirst() {
    switch a {
    case "--only": only = args.popFirst()
    case "--variant": variant = args.popFirst() ?? variant
    default:
        print("unknown argument \(a)")
        exit(64)
    }
}

let variants: [String] =
    switch variant {
    case "all": ["inline-span", "phrase-span", "phrase", "inline", "notools", "iso"]
    default: variant.split(separator: ",").map(String.init)
    }
for v in variants where !["inline-span", "phrase-span", "phrase", "inline", "notools", "iso"].contains(v) {
    print("unknown variant \(v)")
    exit(64)
}

let selected = Fixtures.utterances.filter { only == nil || $0.id.hasPrefix(only ?? "") }
print("# RambleFM spike (WP-53), v5")
print("Reference date: \(Fixtures.context.today) (Wednesday) \(Fixtures.context.now), week starts Monday")
print("Utterances: \(selected.count) (long one: \(Fixtures.longGermanRamble.count) characters)")

/// Without the model, check that the fixtures' expectations follow the resolver: the gold
/// phrase of every expected task must resolve to its expected fields.
func selfCheck(_ utterances: [Utterance]) -> Int32 {
    var failures = 0
    for u in utterances {
        for e in u.expected {
            guard let gold = e.goldWhen else { continue }
            let got = WhenResolver.resolve(gold, in: Fixtures.context)
            if got.fields != e.when || !got.unread.isEmpty {
                failures += 1
                print("MISMATCH \(u.id) \"\(gold)\": got \(got.fields) unread \(got.unread), want \(e.when)")
            }
        }
    }
    print(failures == 0 ? "Self-check: every gold phrase resolves as expected." : "Self-check: \(failures) mismatches.")
    return failures == 0 ? 0 : 1
}

let checkStatus = selfCheck(selected)
fflush(nil)

#if canImport(FoundationModels)
exit(await runFoundationModels(selected, variants: variants))
#else
print("FoundationModels is not available on this platform: only the self-check ran.")
exit(checkStatus)
#endif
