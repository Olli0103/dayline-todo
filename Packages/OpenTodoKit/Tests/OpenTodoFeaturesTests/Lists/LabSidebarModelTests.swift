import Foundation
import Testing
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel

/// The Labs sidebar across several servers: pins, order, hidden projects and saved views
/// are references kept on the device; only projects of the sources passed in show.
@Suite("Lab sidebar")
@MainActor
struct LabSidebarModelTests {
    private static let home = RouteOwner.account(AccountID(rawValue: "a-home"))
    private static let work = RouteOwner.account(AccountID(rawValue: "a-work"))

    /// Two invented servers that share the project ID `p1`.
    private static let sources = [
        LabProjectSource(
            owner: home, name: "Home",
            projects: [
                Project(id: "p2", name: "Garden", position: 2),
                Project(id: "p1", name: "Kitchen", position: 1),
                Project(id: "p3", name: "Attic", position: 3, isArchived: true),
            ]
        ),
        LabProjectSource(
            owner: work, name: "Work",
            projects: [
                Project(id: "p1", name: "Launch", position: 1),
                Project(id: "p4", name: "Büro", position: 2),
            ]
        ),
    ]

    private static func ref(_ id: ProjectID, _ owner: RouteOwner) -> ProjectRef { ProjectRef(id, owner: owner) }

    private func names(_ rows: [LabSidebarContent.Row]) -> [String] { rows.map(\.name) }

    @Test("One section per source, by position, with owner labels and no archived projects")
    func sections() {
        let content = LabSidebarLayout().content(for: Self.sources)
        #expect(content.sources.map(\.name) == ["Home", "Work"])
        #expect(names(content.sources[0].rows) == ["Kitchen", "Garden"])
        #expect(names(content.sources[1].rows) == ["Launch", "Büro"])
        #expect(content.sources[1].rows.map(\.ownerName) == ["Work", "Work"])
        #expect(content.pinned.isEmpty)
        #expect(content.hidden.isEmpty)
    }

    @Test("A pin names its owner: the same ID on another server is not pinned")
    func pins() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setPinned(Self.ref("p2", Self.home), true)
        layout.setPinned(Self.ref("p2", Self.home), true)
        let content = layout.content(for: Self.sources)
        #expect(names(content.pinned) == ["Launch", "Garden"])
        #expect(content.pinned.map(\.ownerName) == ["Work", "Home"])
        #expect(names(content.sources[0].rows) == ["Kitchen"])
        #expect(names(content.sources[1].rows) == ["Büro"])

        layout.setPinned(Self.ref("p1", Self.work), false)
        #expect(names(layout.content(for: Self.sources).pinned) == ["Garden"])
    }

    @Test("Nothing of a missing source or a missing project shows, and it is kept")
    func missingSources() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setPinned(Self.ref("gone", Self.home), true)
        layout.setHidden(Self.ref("p4", Self.work), true)
        layout.addView(name: "Mine", projects: [Self.ref("p1", Self.work)], id: "v1")

        let homeOnly = layout.content(for: [Self.sources[0]])
        #expect(homeOnly.pinned.isEmpty)
        #expect(homeOnly.hidden.isEmpty)
        #expect(homeOnly.sources.isEmpty, "The view's only member is on the missing server")
        #expect(homeOnly.isEmpty)
        #expect(layout.content(for: []).isEmpty)

        let both = layout.content(for: Self.sources)
        #expect(names(both.pinned) == ["Launch"])
        #expect(names(both.hidden) == ["Büro"])
    }

    @Test("Two sources of one owner: only the first counts")
    func duplicateOwner() {
        let twice = [Self.sources[0], LabProjectSource(owner: Self.home, name: "Copy", projects: [Project(id: "x", name: "X")])]
        let content = LabSidebarLayout().content(for: twice)
        #expect(content.sources.map(\.name) == ["Home"])
    }

    @Test("Hidden projects leave their section and the pins, and come back")
    func hiding() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.home), true)
        layout.setHidden(Self.ref("p1", Self.home), true)
        layout.setHidden(Self.ref("p4", Self.work), true)
        var content = layout.content(for: Self.sources)
        #expect(content.pinned.isEmpty)
        #expect(names(content.sources[0].rows) == ["Garden"])
        #expect(names(content.hidden) == ["Kitchen", "Büro"])

        layout.setHidden(Self.ref("p1", Self.home), false)
        content = layout.content(for: Self.sources)
        #expect(names(content.pinned) == ["Kitchen"])
        #expect(names(content.hidden) == ["Büro"])
    }

    @Test("Reordering one source leaves the other alone; new projects follow")
    func reordering() {
        var layout = LabSidebarLayout()
        let shown = [Self.ref("p1", Self.home), Self.ref("p2", Self.home)]
        layout.moveProjects(of: Self.sources[0], shown: shown, fromOffsets: [1], toOffset: 0)
        #expect(names(layout.content(for: Self.sources).sources[0].rows) == ["Garden", "Kitchen"])
        #expect(names(layout.content(for: Self.sources).sources[1].rows) == ["Launch", "Büro"])

        var grown = Self.sources
        grown[0].projects.append(Project(id: "p0", name: "Early", position: 0))
        #expect(names(layout.content(for: grown).sources[0].rows) == ["Garden", "Kitchen", "Early"])
    }

    @Test("Reordering the shown rows keeps hidden rows in their slots")
    func reorderingAroundHidden() {
        let source = LabProjectSource(
            owner: Self.home, name: "Home",
            projects: (1...4).map { Project(id: ProjectID(rawValue: "p\($0)"), name: "N\($0)", position: Double($0)) }
        )
        var layout = LabSidebarLayout()
        layout.setHidden(Self.ref("p2", Self.home), true)
        let shown = layout.content(for: [source]).sources[0].rows.map(\.ref)
        layout.moveProjects(of: source, shown: shown, fromOffsets: [2], toOffset: 0)
        #expect(names(layout.content(for: [source]).sources[0].rows) == ["N4", "N1", "N3"])
        layout.setHidden(Self.ref("p2", Self.home), false)
        #expect(names(layout.content(for: [source]).sources[0].rows) == ["N4", "N2", "N1", "N3"])
    }

    @Test("Pins reorder across servers; rows of another list are refused")
    func reorderingPins() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.home), true)
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setPinned(Self.ref("p4", Self.work), true)
        layout.movePinned(shown: layout.pinned, fromOffsets: [0], toOffset: 3)
        #expect(names(layout.content(for: Self.sources).pinned) == ["Launch", "Büro", "Kitchen"])

        let before = layout
        layout.movePinned(shown: [Self.ref("p2", Self.home)], fromOffsets: [0], toOffset: 1)
        #expect(layout == before)
    }

    @Test("A view shows the projects added to it and those matching its filter")
    func views() {
        var layout = LabSidebarLayout()
        #expect(layout.addView(name: "  ") == nil)
        layout.addView(name: " Focus ", filter: "buro", id: "v1")
        #expect(layout.activeView?.name == "Focus")
        layout.setProject(Self.ref("p1", Self.home), inView: "v1", true)
        layout.setPinned(Self.ref("p1", Self.work), true)

        var content = layout.content(for: Self.sources)
        #expect(content.pinned.isEmpty, "The pinned project is not in the view")
        #expect(names(content.sources.flatMap(\.rows)) == ["Kitchen", "Büro"])

        layout.setProject(Self.ref("p1", Self.home), inView: "v1", false)
        content = layout.content(for: Self.sources)
        #expect(names(content.sources.flatMap(\.rows)) == ["Büro"])

        layout.renameView("v1", to: "Office")
        layout.renameView("v1", to: "")
        #expect(layout.views.map(\.name) == ["Office"])

        layout.activateView(nil)
        #expect(layout.content(for: Self.sources).sources.count == 2)
        layout.activateView("unknown")
        #expect(layout.activeView == nil)
        layout.activateView("v1")
        layout.removeView("v1")
        #expect(layout.activeView == nil)
        #expect(layout.views.isEmpty)
    }

    @Test("A view without members or a filter shows nothing")
    func emptyView() {
        var layout = LabSidebarLayout()
        layout.addView(name: "Empty", id: "v1")
        #expect(layout.content(for: Self.sources).isEmpty)
    }

    @Test("The filter narrows every section, ignoring case and accents")
    func filter() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setHidden(Self.ref("p2", Self.home), true)
        let content = layout.content(for: Self.sources, filter: " BURO ")
        #expect(content.pinned.isEmpty)
        #expect(names(content.sources.flatMap(\.rows)) == ["Büro"])
        #expect(content.hidden.isEmpty)
        #expect(names(layout.content(for: Self.sources, filter: "gar").hidden) == ["Garden"])
    }

    @Test("Forgetting an owner drops its references only")
    func forgetting() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.home), true)
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setHidden(Self.ref("p4", Self.work), true)
        layout.addView(name: "Both", projects: [Self.ref("p1", Self.home), Self.ref("p1", Self.work)], id: "v1")
        layout.forget(Self.work)
        #expect(layout.pinned == [Self.ref("p1", Self.home)])
        #expect(layout.hidden.isEmpty)
        #expect(layout.views[0].projects == [Self.ref("p1", Self.home)])
    }

    @Test("The layout survives a relaunch; other versions and damaged data give an empty one")
    func storage() throws {
        let suite = "LabSidebarModelTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LabSidebarStore(defaults: defaults, key: "labs")

        let model = LabSidebarModel(store: store)
        #expect(model.layout == LabSidebarLayout())
        model.update { _ in }
        #expect(defaults.data(forKey: "labs") == nil, "Nothing is written without a change")
        model.update {
            $0.setPinned(Self.ref("p1", Self.work), true)
            $0.setHidden(Self.ref("p2", Self.home), true)
            $0.addView(name: "Focus", filter: "la", id: "v1")
        }
        #expect(LabSidebarModel(store: store).layout == model.layout)

        let data = try #require(defaults.data(forKey: "labs"))
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\"version\":1"))
        for name in ["Launch", "Garden", "Home", "Work"] {
            #expect(!text.contains(name), "No project or server name is stored")
        }

        defaults.set(Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8), forKey: "labs")
        #expect(store.load() == LabSidebarLayout())
        defaults.set(Data("{".utf8), forKey: "labs")
        #expect(store.load() == LabSidebarLayout())
    }
}

/// The Labs String Catalog (App/Shared/Labs/Labs.xcstrings), read from the repository:
/// every string has English and German text with the same placeholders.
@Suite("Lab sidebar strings")
struct LabSidebarStringsTests {
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Lists/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        guard let data = try? Data(contentsOf: url.appendingPathComponent("App/Shared/Labs/Labs.xcstrings")),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
        }
    }()

    @Test("Every string has English and German text with the same placeholders")
    func translated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/Labs/Labs.xcstrings is readable")
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            for language in ["en", "de"] {
                #expect((values[language] ?? "").contains("%@") == key.contains("%@"), "\(key) in \(language)")
            }
        }
    }

    @Test("Every key the view uses is in the catalog")
    func keysUsed() throws {
        let catalog = try #require(Self.catalog)
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let source = try String(contentsOf: url.appendingPathComponent("App/Shared/Labs/LabSidebarText.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"Text\("((?:[^"\\]|\\.)*)", tableName: "Labs"\)"#)
        let matches = pattern.matches(in: source, range: NSRange(source.startIndex..., in: source))
        #expect(!matches.isEmpty)
        for match in matches {
            let literal = String(source[try #require(Range(match.range(at: 1), in: source))])
            let key = literal.replacingOccurrences(of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression)
            #expect(catalog[key] != nil, "\(key) is in Labs.xcstrings")
        }
        #expect(catalog.count == matches.count, "The catalog has no unused strings")
    }
}
