#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

/// Help › Dayline Help (⌘?) in its own window, so it can stay beside the tasks: the articles
/// in a searchable sidebar, the chosen one beside it (docs/help/README.md).
struct MacHelpScene: Scene {
    static let id = "help"

    var body: some Scene {
        Window(Text("Dayline Help", tableName: "Help"), id: Self.id) {
            MacHelpView()
                .appAccent()
        }
        .defaultSize(width: 860, height: 620)
        // The Help menu opens it; a second item in the Window menu is not needed.
        .commandsRemoved()
        .restorationBehavior(.disabled)
    }
}

/// The Help menu's command. It replaces the system's, which looks for an Apple Help Book.
struct MacHelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button {
                openWindow(id: MacHelpScene.id)
            } label: {
                Text("Dayline Help", tableName: "Help")
            }
            .keyboardShortcut("?")
        }
    }
}

/// Settings › About: opens the same window.
struct OpenHelpSection: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section {
            Button {
                openWindow(id: MacHelpScene.id)
            } label: {
                Text("Open Dayline Help", tableName: "Help")
            }
            .accessibilityIdentifier("settings-help")
        } footer: {
            Text("Guides and fixes, also offline.", tableName: "Help")
        }
    }
}

private struct MacHelpView: View {
    @Environment(\.locale) private var locale

    var body: some View {
        if let library = AppHelp.library(for: locale), let first = library.articles.first {
            MacHelpBrowser(library: library, first: first.id)
        } else {
            HelpUnavailableView()
        }
    }
}

private struct MacHelpBrowser: View {
    let library: HelpLibrary

    /// The articles opened so far, the current one last.
    @State private var history: [HelpArticle.ID]
    @State private var query = ""

    init(library: HelpLibrary, first: HelpArticle.ID) {
        self.library = library
        _history = State(initialValue: [first])
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The sidebar's selection. A search without the current article selects nothing; the
    /// article stays.
    private var selection: Binding<HelpArticle.ID?> {
        Binding {
            history.last
        } set: { id in
            if let id { open(id) }
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            if let article = history.last.flatMap(library.article) {
                HelpArticleView(article: article, library: library, open: open)
                    .navigationSubtitle(Text(verbatim: article.title))
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button {
                                history.removeLast()
                            } label: {
                                Label {
                                    Text("Back", tableName: "Help")
                                } icon: {
                                    Image(systemName: "chevron.backward")
                                }
                            }
                            .keyboardShortcut("[")
                            .disabled(history.count < 2)
                            .accessibilityIdentifier("help-back")
                        }
                    }
            }
        }
        .frame(minWidth: 640, minHeight: 400)
    }

    private var sidebar: some View {
        let results = library.search(query)
        return List(selection: selection) {
            if isSearching {
                ForEach(results) { result in
                    HelpArticleRow(article: result.article, detail: result.excerpt)
                        .tag(result.id)
                        .accessibilityIdentifier("help-row-\(result.id)")
                }
            } else {
                ForEach(library.sections) { section in
                    Section {
                        ForEach(section.articles) { article in
                            Label {
                                Text(verbatim: article.title)
                            } icon: {
                                Image(systemName: article.symbol)
                            }
                            .tag(article.id)
                            .accessibilityIdentifier("help-row-\(article.id)")
                        }
                    } header: {
                        Text(verbatim: section.title)
                    }
                }
            }
        }
        .overlay {
            if isSearching, results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: Text("Search Help", tableName: "Help"))
        .accessibilityIdentifier("help-library")
    }

    private func open(_ id: HelpArticle.ID) {
        guard id != history.last else { return }
        history.append(id)
    }
}
#endif
