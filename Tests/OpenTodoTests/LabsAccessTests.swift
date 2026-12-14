import Foundation
import Testing
@testable import OpenTodo

@MainActor
struct LabsAccessGateTests {
    private func withDefaults(_ test: (UserDefaults) -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        test(defaults)
    }

    @Test func revealDoesNotStartTheExperiment() throws {
        try withDefaults { defaults in
            let gate = LabsAccessGate(defaults: defaults)
            gate.setMultiServerEnabled(true)
            gate.presentMultiServerLab(from: UUID())
            #expect(!gate.isRevealed)
            #expect(gate.multiServerLabPresenter == nil)
            gate.reveal()
            #expect(gate.isRevealed)
            #expect(!gate.isMultiServerLabAvailable)
            gate.setMultiServerEnabled(true)
            #expect(LabsAccessGate(defaults: defaults).isMultiServerLabAvailable)
            gate.hide()
            #expect(!LabsAccessGate(defaults: defaults).isRevealed)
            gate.reveal()
            #expect(!gate.isMultiServerEnabled)
        }
    }

    @Test func hidingOrDisablingClosesTheCurrentWindow() throws {
        try withDefaults { defaults in
            let gate = LabsAccessGate(defaults: defaults)
            gate.reveal()
            let a = UUID()
            let b = UUID()
            gate.setMultiServerEnabled(true)
            gate.presentMultiServerLab(from: a)
            gate.presentMultiServerLab(from: b)
            gate.dismissMultiServerLab(from: a)
            #expect(gate.multiServerLabPresenter == b)
            gate.setMultiServerEnabled(false)
            #expect(gate.multiServerLabPresenter == nil)
            #expect(gate.isRevealed)
            gate.setMultiServerEnabled(true)
            gate.presentMultiServerLab(from: a)
            gate.hide()
            #expect(gate.multiServerLabPresenter == nil)
        }
    }

    @Test func migrationDiscardsOldCodesAndStartsHidden() throws {
        try withDefaults { defaults in
            defaults.set("old", forKey: "LabsAccess.unlockCode")
            defaults.set(true, forKey: "LabsAccess.multiServerEnabled")
            let gate = LabsAccessGate(defaults: defaults)
            #expect(defaults.object(forKey: "LabsAccess.unlockCode") == nil)
            #expect(!gate.isRevealed)
            gate.reveal()
            #expect(!gate.isMultiServerLabAvailable)
        }
    }
}
