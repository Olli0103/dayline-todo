import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The Labs sidebar across several servers: `Section`s to place inside a `List` (it has
/// none of its own). A Views section (filter field, saved views), the pinned projects of
/// all servers, one section per source, and the hidden projects on request.
///
/// Pins, order, hidden projects and views are kept on this device (``LabSidebarStore``)
/// as references; only projects of `sources` are shown (``LabSidebarLayout/content(for:filter:)``).
struct LabSidebar: View {
    private let sources: [LabProjectSource]
    private let onOpen: (ProjectRef) -> Void
    private let model: LabSidebarModel

    @State private var filter = ""
    @State private var showsHidden = false
    @State private var naming: Naming?
    @State private var name = ""

    private enum Naming: Equatable {
        case new
        case rename(String)
    }

    init(sources: [LabProjectSource], model: LabSidebarModel, onOpen: @escaping (ProjectRef) -> Void) {
        self.sources = sources
        self.model = model
        self.onOpen = onOpen
    }

    var body: some View {
        let content = model.layout.content(for: sources, filter: filter)

        if !content.pinned.isEmpty {
            let shown = content.pinned.map(\.ref)
            let move: (IndexSet, Int) -> Void = { from, to in
                model.update { $0.movePinned(shown: shown, fromOffsets: from, toOffset: to) }
            }
            Section {
                ForEach(content.pinned) { row in
                    projectRow(row, shown: shown, move: move, favorite: true)
                }
                .onMove(perform: move)
            } header: {
                LabSidebarText.pinned
            }
        }

        ForEach(sources, id: \.owner) { source in
            let rows = content.sources.first { $0.owner == source.owner }?.rows ?? []
            serverSection(source, rows: rows)
        }

        Section {
            TextField(text: $filter, prompt: LabSidebarText.filterPrompt) { LabSidebarText.filterPrompt }
                .autocorrectionDisabled()
                .accessibilityIdentifier("lab-filter")
            viewRow(nil, isActive: content.activeView == nil)
            ForEach(content.views) { view in
                viewRow(view, isActive: content.activeView?.id == view.id)
            }
            Button {
                name = ""
                naming = .new
            } label: {
                Label {
                    LabSidebarText.newView
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .accessibilityIdentifier("lab-new-view")
            .alert(
                naming == .new ? LabSidebarText.newViewTitle : LabSidebarText.renameViewTitle,
                isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
            ) {
                TextField(text: $name) { LabSidebarText.viewName }
                Button(role: .cancel) {
                } label: {
                    LabSidebarText.cancel
                }
                Button {
                    saveName()
                } label: {
                    LabSidebarText.save
                }
            } message: {
                if naming == .new { LabSidebarText.newViewMessage }
            }
            if showsHidden || !content.hidden.isEmpty {
                Toggle(isOn: $showsHidden) { LabSidebarText.showHidden }
                    .accessibilityIdentifier("lab-show-hidden")
            }
        } header: {
            LabSidebarText.views
        }

        if content.isEmpty && sources.isEmpty {
            Section {
                LabSidebarText.noProjects
                    .foregroundStyle(.secondary)
            }
        }

        if showsHidden, !content.hidden.isEmpty {
            Section {
                ForEach(content.hidden) { row in
                    projectRow(row, shown: [], move: nil)
                }
            } header: {
                LabSidebarText.hidden
            }
        }
    }

    private func serverSection(_ source: LabProjectSource, rows: [LabSidebarContent.Row]) -> some View {
        let expanded = model.layout.isExpanded(source.owner)
        let shown = rows.map(\.ref)
        let move: (IndexSet, Int) -> Void = { from, to in
            model.update { $0.moveProjects(of: source, shown: shown, fromOffsets: from, toOffset: to) }
        }
        return Section {
            HStack {
                Button {
                    model.update { $0.toggleServer(source.owner) }
                } label: {
                    HStack {
                        Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                            .font(.caption.bold()).frame(width: 14)
                        Text(verbatim: source.name).font(.headline)
                        Spacer()
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? Text("Expanded", tableName: "QuickAdd") : Text("Collapsed", tableName: "QuickAdd"))
                .accessibilityIdentifier("lab-server-\(source.owner.storageValue)")
                if !source.workspaces.isEmpty {
                    Menu {
                        ForEach(source.workspaces) { space in
                            Toggle(isOn: Binding(
                                get: { model.layout.includes(space.id, on: source.owner) },
                                set: { value in model.update { $0.setIncluded(space.id, on: source.owner, value) } }
                            )) { WorkspaceText.name(of: space) }
                        }
                    } label: {
                        Label { WorkspaceText.title } icon: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .accessibilityValue(Text(verbatim: source.name))
                }
            }
            if expanded {
                ForEach(rows) { row in
                    projectRow(row, shown: shown, move: move)
                        .padding(.leading, CGFloat(min(row.depth, 6)) * 16)
                }
                .onMove(perform: move)
                if rows.isEmpty { LabSidebarText.noProjects.foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Saved views

    /// A saved view's row, or "All Projects" for `nil`.
    @ViewBuilder
    private func viewRow(_ view: LabSavedView?, isActive: Bool) -> some View {
        let row = Button {
            model.update { $0.activateView(view?.id) }
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let view {
                        Text(verbatim: view.name).lineLimit(1)
                        if !view.filter.isEmpty {
                            LabSidebarText.viewFilter(view.filter)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        LabSidebarText.allProjects
                    }
                }
                Spacer(minLength: 0)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("lab-view-\(view?.id ?? "all")")

        if let view {
            row
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        model.update { $0.removeView(view.id) }
                    } label: {
                        LabSidebarText.deleteView
                    }
                }
                .contextMenu {
                    Button {
                        name = view.name
                        naming = .rename(view.id)
                    } label: {
                        LabSidebarText.rename
                    }
                    Button(role: .destructive) {
                        model.update { $0.removeView(view.id) }
                    } label: {
                        LabSidebarText.deleteView
                    }
                }
        } else {
            row
        }
    }

    private func saveName() {
        switch naming {
        case .new:
            model.update { $0.addView(name: name, filter: filter) }
        case let .rename(id):
            model.update { $0.renameView(id, to: name) }
        case nil:
            break
        }
        naming = nil
    }

    // MARK: Project rows

    /// A project's row. `shown` and `move` are its section's rows and reordering; `nil`
    /// for a section without an order (the hidden projects).
    private func projectRow(
        _ row: LabSidebarContent.Row, shown: [ProjectRef], move: ((IndexSet, Int) -> Void)?, favorite: Bool = false
    ) -> some View {
        Button {
            onOpen(row.ref)
        } label: {
            HStack(spacing: 8) {
                ProjectColorDot(row.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.name)
                    if favorite || row.isHidden {
                        Text(verbatim: row.ownerName).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if row.isPinned, !row.isHidden {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(LabSidebarText.pinned)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lab-\(favorite ? "favorite" : "project")-\(row.ref.owner.storageValue)-\(row.ref.value.rawValue)")
        .swipeActions(edge: .leading) {
            if !row.isHidden { pinButton(row) }
        }
        .swipeActions(edge: .trailing) {
            hideButton(row)
        }
        .contextMenu {
            if !row.isHidden { pinButton(row) }
            hideButton(row)
            if let move, let index = shown.firstIndex(of: row.ref) {
                Divider()
                Button {
                    move([index], index - 1)
                } label: {
                    Label {
                        LabSidebarText.moveUp
                    } icon: {
                        Image(systemName: "arrow.up")
                    }
                }
                .disabled(index == 0)
                Button {
                    move([index], index + 2)
                } label: {
                    Label {
                        LabSidebarText.moveDown
                    } icon: {
                        Image(systemName: "arrow.down")
                    }
                }
                .disabled(index == shown.count - 1)
            }
            if !model.layout.views.isEmpty {
                Divider()
                Menu {
                    ForEach(model.layout.views) { view in
                        let isMember = view.projects.contains(row.ref)
                        Button {
                            model.update { $0.setProject(row.ref, inView: view.id, !isMember) }
                        } label: {
                            if isMember {
                                Label {
                                    Text(verbatim: view.name)
                                } icon: {
                                    Image(systemName: "checkmark")
                                }
                            } else {
                                Text(verbatim: view.name)
                            }
                        }
                    }
                } label: {
                    LabSidebarText.addToView
                }
            }
        }
    }

    private func pinButton(_ row: LabSidebarContent.Row) -> some View {
        Button {
            model.update { $0.setPinned(row.ref, !row.isPinned) }
        } label: {
            Label {
                row.isPinned ? LabSidebarText.unpin : LabSidebarText.pin
            } icon: {
                Image(systemName: row.isPinned ? "star.slash" : "star")
            }
        }
        .tint(.orange)
    }

    private func hideButton(_ row: LabSidebarContent.Row) -> some View {
        Button {
            model.update { $0.setHidden(row.ref, !row.isHidden) }
        } label: {
            Label {
                row.isHidden ? LabSidebarText.show : LabSidebarText.hide
            } icon: {
                Image(systemName: row.isHidden ? "eye" : "eye.slash")
            }
        }
    }
}
