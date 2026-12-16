#if os(iOS)
import OpenTodoFeatures
import SwiftUI

/// Where Settings › Help leads: the list, or an article in it.
enum HelpRoute: Hashable {
    case library
    case article(HelpArticle.ID)
}

/// The help on iPhone, pushed in the Settings sheet: every article by section, searchable,
/// without a connection (docs/help/README.md).
struct HelpScreen: View {
    let route: HelpRoute
    /// Pushes another page.
    let push: (HelpRoute) -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        if let library = AppHelp.library(for: locale) {
            switch route {
            case .library:
                HelpLibraryList(library: library)
            case let .article(id):
                if let article = library.article(id) {
                    HelpArticleView(article: article, library: library) { push(.article($0)) }
                        // The article starts with its own large title.
                        .navigationTitle(Text("Help", tableName: "Help"))
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        } else {
            HelpUnavailableView()
        }
    }
}

struct SidebarHelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var path: [HelpRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            HelpScreen(route: .library) { path.append($0) }
                .navigationDestination(for: HelpRoute.self) { route in
                    HelpScreen(route: route) { path.append($0) }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
        }
    }
}

private struct HelpLibraryList: View {
    let library: HelpLibrary

    @State private var query = ""

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let results = library.search(query)
        List {
            if isSearching {
                ForEach(results) { result in
                    row(result.article, detail: result.excerpt)
                }
            } else {
                ForEach(library.sections) { section in
                    Section {
                        ForEach(section.articles) { article in
                            row(article, detail: article.summary)
                        }
                    } header: {
                        Text(verbatim: section.title)
                            .textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if isSearching, results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(
            text: $query, placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Search Help", tableName: "Help")
        )
        .navigationTitle(Text("Help", tableName: "Help"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("help-library")
    }

    private func row(_ article: HelpArticle, detail: String) -> some View {
        NavigationLink(value: HelpRoute.article(article.id)) {
            HelpArticleRow(article: article, detail: detail)
        }
        .accessibilityIdentifier("help-row-\(article.id)")
    }
}
#endif
