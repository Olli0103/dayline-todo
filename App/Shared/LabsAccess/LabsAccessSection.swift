import OpenTodoDesignSystem
import SwiftUI

extension View {
    func revealsLabsAccess(gate: LabsAccessGate = .shared) -> some View {
        contentShape(.rect)
            .onTapGesture(count: 5) { gate.reveal() }
            .accessibilityIdentifier("settings-app-version")
    }
}

struct LabsAccessSection: View {
    var gate = LabsAccessGate.shared
    @State private var presenter = UUID()

    var body: some View {
        if gate.isRevealed {
            Section {
                Toggle(isOn: Binding(get: { gate.isMultiServerEnabled }, set: { gate.setMultiServerEnabled($0) })) {
                    Text("Multi-Server Lab", tableName: "LabsAccess")
                }
                .accessibilityIdentifier("labs-multi-server-toggle")
                if gate.isMultiServerLabAvailable {
                    Button {
                        gate.presentMultiServerLab(from: presenter)
                    } label: {
                        Text("Open Multi-Server Lab", tableName: "LabsAccess")
                    }
                    .accessibilityIdentifier("labs-multi-server-open")
                    .sheet(isPresented: isPresenting) {
                        if gate.isMultiServerLabAvailable { MultiServerLabView().appAccent() }
                    }
                }
                Button { gate.hide() } label: {
                    Text("Hide Labs", tableName: "LabsAccess")
                }
                .accessibilityIdentifier("labs-hide")
            } header: {
                Text("Labs", tableName: "LabsAccess")
            } footer: {
                Text("Hiding Labs turns off experiments and keeps your test accounts.", tableName: "LabsAccess")
            }
        }
    }

    private var isPresenting: Binding<Bool> {
        Binding {
            gate.multiServerLabPresenter == presenter
        } set: { presented in
            if !presented { gate.dismissMultiServerLab(from: presenter) }
        }
    }
}
