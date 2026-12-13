#if DEBUG && canImport(SwiftUI)
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

/// ``ProjectColorDot`` for every kind of server value: the sample projects' colours, the
/// short form, colours that need the outline in light or dark mode, and values that
/// can't be read (neutral dot). Each dot sits before a name, as in a project row, with the
/// raw value under it. DEBUG only; used by `#Preview`s and the snapshot tests.
struct ProjectColorDotGallery: View {
    var language: FixtureLanguage = .english

    struct Entry {
        var name: String
        var color: String?
    }

    static func entries(_ language: FixtureLanguage) -> [Entry] {
        let projects = Fixtures.sample(language, now: Gallery.now, calendar: Gallery.calendar).projects
        let samples = projects.sortedForList().map { Entry(name: $0.name, color: $0.color) }
        return samples + [
            Entry(name: "#ABC", color: "#ABC"),  // short form
            Entry(name: "#ffffff", color: "#ffffff"),  // outline in light mode
            Entry(name: "#000000", color: "#000000"),  // outline in dark mode
            Entry(name: "red", color: "red"),  // not a known format: neutral
            Entry(name: "#12345", color: "#12345"),  // malformed: neutral
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(Self.entries(language).enumerated()), id: \.offset) { _, entry in
                Label {
                    // The raw value under the name, so both keep the full width at
                    // large text sizes.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.name)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: entry.color ?? "nil")
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } icon: {
                    ProjectColorDot(entry.color)
                }
            }
        }
    }
}

#Preview("ProjectColorDot") {
    PreviewMatrix(width: Gallery.width) { ProjectColorDotGallery() }
}
#endif
