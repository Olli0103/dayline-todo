import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// A separate view tree. Nothing registered with App Intents, widgets, Watch or
/// reminders follows a Labs repository. Opening the sheet does not connect to a
/// real server until the tester explicitly chooses the connected mode.
struct MultiServerLabView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var coordinator: AccountCoordinator?
    @State private var sidebar: LabSidebarModel?
    @State private var service: LiveSignInService?
    @State private var access = AccessLoginController()
    @State private var closing = false
    @State private var problem: LabProblem?
    @State private var loginProblem: LabProblem?
    @State private var login: LabLogin?
    @State private var removal: AccountCoordinator.Server?
    @State private var destination: LabDestination?
    @MainActor private static var inUse = false

    var body: some View {
        NavigationStack {
            List {
                if let coordinator, let sidebar {
                    if !coordinator.servers.isEmpty {
                        Section {
                            Button {
                                destination = .today
                            } label: {
                                Label {
                                    lab("Today")
                                } icon: {
                                    Image(systemName: "sun.max")
                                }
                            }
                            .accessibilityIdentifier("labs-today")
                            Button {
                                destination = .inbox
                            } label: {
                                Label {
                                    lab("Inbox")
                                } icon: {
                                    Image(systemName: "tray")
                                }
                            }
                            .accessibilityIdentifier("labs-inbox")
                        } footer: {
                            lab("These lists combine the selected workspace on each server.")
                        }
                        LabSidebar(
                            sources: coordinator.servers.map {
                                LabProjectSource(
                                    owner: $0.id, name: $0.name, projects: $0.projects, workspaces: $0.workspaces)
                            },
                            model: sidebar,
                            onOpen: { ref in destination = .project(ref) })
                    }
                    servers(coordinator)
                    Section {
                        Button {
                            Task { await stop() }
                        } label: {
                            lab("Change test mode")
                        }
                    }
                } else {
                    Section {
                        Button {
                            start(samples: true)
                        } label: {
                            Label {
                                lab("Try two sample servers")
                            } icon: {
                                Image(systemName: "square.stack.3d.up")
                            }
                        }
                        Button {
                            start(samples: false)
                        } label: {
                            Label {
                                lab("Connect test servers")
                            } icon: {
                                Image(systemName: "network")
                            }
                        }
                    } footer: {
                        lab(
                            "Browse tasks without editing them. Labs stores its accounts separately. Your everyday account, widgets and Watch stay unchanged."
                        )
                    }
                }
            }
            .disabled(closing || coordinator?.busy == true)
            .navigationTitle(lab("Multi-server test"))
            .navigationDestination(item: $destination) { route in
                if let coordinator {
                    LabTasks(coordinator: coordinator, route: route)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { doneButton }
                        }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { doneButton }
                if let coordinator, service != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await coordinator.refresh() }
                        } label: {
                            Label {
                                lab("Refresh")
                            } icon: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(coordinator.busy)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 470, idealHeight: 600)
        #endif
        .onChange(of: phase) { _, value in
            coordinator?.setActive(value == .active && LabsAccessGate.shared.isMultiServerLabAvailable)
        }
        .onDisappear {
            access.finish(.cancelled)
            login = nil
            coordinator?.setActive(false)
            Task { await stop() }
        }
        .sheet(
            item: $login,
            onDismiss: {
                if let loginProblem {
                    problem = loginProblem
                    self.loginProblem = nil
                }
            }
        ) { flow in
            SignInFlowView(model: flow.model, onCancel: { login = nil })
                .accessLoginSheet(access)
        }
        .alert(item: $problem) { error in
            Alert(title: lab("Multi-server test"), message: error.message, dismissButton: .default(lab("OK")))
        }
        .confirmationDialog(
            lab("Remove this server from Labs?"),
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            presenting: removal
        ) { server in
            Button(role: .destructive) {
                Task {
                    guard let coordinator, let sidebar else { return }
                    do {
                        try await coordinator.remove(server.id)
                        sidebar.update { $0.forget(server.id) }
                    } catch { problem = LabProblem(error) }
                }
            } label: {
                lab("Remove from Labs")
            }
        } message: { server in
            Text(verbatim: server.name)
            lab("Only the local Labs copy and its credentials will be removed.")
        }
    }

    private var doneButton: some View {
        Button { dismiss() } label: { lab("Done") }
            .accessibilityIdentifier("labs-multi-server-done")
    }

    @ViewBuilder private func servers(_ coordinator: AccountCoordinator) -> some View {
        Section {
            ForEach(coordinator.servers) { server in
                HStack {
                    VStack(alignment: .leading) {
                        Text(verbatim: server.name).font(.headline)
                        if server.needsLogin {
                            lab("Sign in again").foregroundStyle(.orange)
                        } else if server.status.isOffline {
                            lab("Offline").foregroundStyle(.secondary)
                        } else if server.status.lastError != nil {
                            lab("Sync problem").foregroundStyle(.orange)
                        } else if let last = server.status.lastSyncedAt {
                            Text(last, style: .relative).foregroundStyle(.secondary)
                        }
                        if let name = server.workspaces.first(where: { $0.id == server.workspace })?.name {
                            Text(verbatim: name).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        ForEach(server.workspaces) { workspace in
                            Button {
                                do { try coordinator.select(server.id, workspace: workspace.id) } catch {
                                    problem = LabProblem(error)
                                }
                            } label: {
                                if workspace.id == server.workspace {
                                    Label(workspace.name, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: workspace.name)
                                }
                            }
                        }
                        if service != nil {
                            Button {
                                signIn(coordinator, for: server)
                            } label: {
                                lab("Sign in again")
                            }
                            Button(role: .destructive) {
                                removal = server
                            } label: {
                                lab("Remove from Labs")
                            }
                        }
                    } label: {
                        Label {
                            lab("Server and workspace")
                        } icon: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(Text(verbatim: server.name))
                    .accessibilityIdentifier("labs-server-menu-\(server.id.storageValue)")
                    .menuStyle(.borderlessButton)
                }
            }
            ForEach(coordinator.unavailable, id: \.self) { name in
                LabeledContent {
                    Button {
                        do { try coordinator.retry(name) } catch { problem = LabProblem(error) }
                    } label: {
                        lab("Retry")
                    }
                } label: {
                    lab("Could not open")
                    Text(verbatim: name)
                }
            }
            if service != nil, coordinator.servers.count + coordinator.unavailable.count < AccountCoordinator.limit {
                Button {
                    signIn(coordinator)
                } label: {
                    Label {
                        lab("Add server")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
        } header: {
            service == nil ? lab("Sample servers") : lab("Test servers")
        }
    }

    private func start(samples: Bool) {
        guard LabsAccessGate.shared.isMultiServerLabAvailable else { return }
        guard !Self.inUse else { problem = LabProblem(AccountCoordinator.Failure.busy); return }
        do {
            if samples {
                coordinator = try AccountCoordinator.samples()
            } else {
                let presenter = TimeLimitedAccessLogin(
                    access.presenter,
                    cancel: { [access] in
                        await access.finish(.cancelled)
                    })
                let pair = try AccountCoordinator.labs(presenter: presenter)
                coordinator = pair.0
                service = pair.1
            }
            let key = samples ? "OpenTodoSampleLabSidebar" : "OpenTodoLabSidebar"
            sidebar = LabSidebarModel(store: LabSidebarStore(key: key))
            Self.inUse = true
            coordinator?.setActive(phase == .active)
        } catch { problem = LabProblem(error) }
    }

    private func stop() async {
        guard let current = coordinator, !closing else { return }
        closing = true
        await current.close()
        coordinator = nil
        sidebar = nil
        service = nil
        destination = nil
        Self.inUse = false
        closing = false
    }

    private func signIn(_ coordinator: AccountCoordinator, for server: AccountCoordinator.Server? = nil) {
        guard let service else { return }
        let model = SignInModel(service: service, defaultServer: server?.name ?? "")
        model.onFinish = { [weak model] result in
            guard LabsAccessGate.shared.isMultiServerLabAvailable, let model, login?.model === model else { return }
            login = nil
            do { try coordinator.connect(result, renewing: server?.id) } catch { loginProblem = LabProblem(error) }
        }
        login = LabLogin(model: model)
    }
}

private struct LabLogin: Identifiable {
    let id = UUID()
    let model: SignInModel
}

private enum LabDestination: Hashable {
    case today, inbox
    case project(ProjectRef)
}

private struct LabTasks: View {
    let coordinator: AccountCoordinator
    let route: LabDestination

    var body: some View {
        List {
            switch route {
            case let .project(ref):
                if let server = coordinator.resolve(ref) {
                    LabTaskSection(server: server, route: route)
                } else {
                    lab("This project is no longer available.")
                }
            case .today, .inbox:
                ForEach(coordinator.servers) { server in
                    LabTaskSection(server: server, route: route)
                }
            }
        }
        .navigationTitle(title)
    }

    private var title: Text {
        switch route {
        case .today: lab("Today")
        case .inbox: lab("Inbox")
        case let .project(ref):
            Text(verbatim: coordinator.resolve(ref)?.projects.first { $0.id == ref.value }?.name ?? "")
        }
    }
}

private struct LabTaskSection: View {
    let server: AccountCoordinator.Server
    let route: LabDestination
    @State private var rows: [TaskItem]?

    var body: some View {
        Section {
            if let rows {
                if rows.isEmpty { lab("No tasks").foregroundStyle(.secondary) }
                ForEach(rows) { item in
                    Text(taskTitle: item.title, locale: .current)
                        #if os(macOS)
                        // Mac lists flatten sections, and servers may share task IDs.
                        .id(TaskRef(item.id, owner: server.id))
                        #endif
                }
            } else {
                ProgressView()
            }
        } header: {
            Text(verbatim: [server.name, workspace].compactMap { $0 }.joined(separator: " · "))
        }
        .task(id: route) {
            switch route {
            case let .project(ref):
                guard ref.owner == server.id else { return }
                for await tasks in server.repository.project(ref.value) { rows = tasks }
            case .today:
                for await buckets in server.repository.today() { rows = buckets.all }
            case .inbox:
                for await tasks in server.repository.inbox() { rows = tasks }
            }
        }
    }

    private var workspace: String? {
        if case let .project(ref) = route { return server.workspaceName(for: ref.value) }
        return server.workspaces.first { $0.id == server.workspace }?.name
    }
}

private func lab(_ key: LocalizedStringKey) -> Text { Text(key, tableName: "MultiServer") }

private struct LabProblem: Identifiable {
    let id = UUID()
    let message: Text

    init(_ error: any Error) {
        switch error as? AccountCoordinator.Failure {
        case .identity: message = lab("Use a different server or renew the original account with a confirmed identity.")
        case .capacity: message = lab("Labs supports two servers.")
        case .pendingChanges: message = lab("This server still has unsent changes. Refresh before removing it.")
        case .busy: message = lab("Close the other test window first.")
        case .missing: message = lab("This server or workspace is no longer available.")
        default: message = lab("Labs could not read or save all local data. Check storage and sign in again.")
        }
    }
}
