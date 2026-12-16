import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The projects of one account for ``LabSidebar``: one source per server.
struct LabSidebarSource {
    let owner: RouteOwner
    /// The owner label on the source's rows and its section header.
    let name: String
    /// Every project the account can access.
    let projects: [OpenTodoModel.Project]
}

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

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var justPinned: ProjectRef?
    @State private var filter = ""
    @State private var showsHidden = false
    @State private var naming: Naming?
    @State private var name = ""

    private enum Naming: Equatable {
        case new
        case rename(String)
    }

    init(sources: [LabSidebarSource], model: LabSidebarModel, onOpen: @escaping (ProjectRef) -> Void) {
        self.sources = sources.map { LabProjectSource(owner: $0.owner, name: $0.name, projects: $0.projects) }
        self.model = model
        self.onOpen = onOpen
    }

    var body: some View {
        let content = model.layout.content(for: sources, filter: filter)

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

        if !content.pinned.isEmpty {
            let shown = content.pinned.map(\.ref)
            let move: (IndexSet, Int) -> Void = { from, to in
                model.update { $0.movePinned(shown: shown, fromOffsets: from, toOffset: to) }
            }
            Section {
                ForEach(content.pinned) { row in
                    projectRow(row, shown: shown, move: move)
                }
                .onMove(perform: move)
            } header: {
                LabSidebarText.pinned
            }
        }

        ForEach(content.sources) { section in
            let shown = section.rows.map(\.ref)
            let move: (IndexSet, Int) -> Void = { from, to in
                guard let source = sources.first(where: { $0.owner == section.owner }) else { return }
                model.update { $0.moveProjects(of: source, shown: shown, fromOffsets: from, toOffset: to) }
            }
            Section {
                ForEach(section.rows) { row in
                    projectRow(row, shown: shown, move: move)
                }
                .onMove(perform: move)
            } header: {
                Text(verbatim: section.name)
            }
        }

        if content.isEmpty {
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
        _ row: LabSidebarContent.Row, shown: [ProjectRef], move: ((IndexSet, Int) -> Void)?
    ) -> some View {
        Button {
            onOpen(row.ref)
        } label: {
            HStack(spacing: 8) {
                ProjectColorDot(row.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.name)
                        .lineLimit(1)
                    Text(verbatim: row.ownerName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if row.isPinned, !row.isHidden {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(LabSidebarText.pinned)
                        .scaleEffect(justPinned == row.ref && !reduced ? 1.28 : 1)
                        .animation(reduced ? nil : .bouncy(duration: 0.3), value: justPinned)
                        .task(id: justPinned) {
                            guard justPinned == row.ref else { return }
                            try? await Task.sleep(for: .milliseconds(450))
                            if !Task.isCancelled { justPinned = nil }
                        }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lab-project-\(row.ref.owner.storageValue)-\(row.ref.value.rawValue)")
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
            justPinned = row.isPinned ? nil : row.ref
            model.update { $0.setPinned(row.ref, !row.isPinned) }
        } label: {
            Label {
                row.isPinned ? LabSidebarText.unpin : LabSidebarText.pin
            } icon: {
                Image(systemName: row.isPinned ? "pin.slash" : "pin")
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
