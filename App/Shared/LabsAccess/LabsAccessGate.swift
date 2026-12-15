import Foundation
import Observation

/// Shared by Settings windows. Five taps reveal the controls on this device.
/// This is a discoverability preference, not an authorization boundary.
@MainActor
@Observable
final class LabsAccessGate {
    static let shared = LabsAccessGate(defaults: .standard)

    private enum Key {
        static let revealed = "LabsAccess.revealed"
        static let enabled = "LabsAccess.multiServerEnabled"
    }

    private let defaults: UserDefaults
    private(set) var isRevealed: Bool
    private(set) var isMultiServerEnabled: Bool
    private(set) var multiServerLabPresenter: UUID?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        isRevealed = defaults.bool(forKey: Key.revealed)
        isMultiServerEnabled = defaults.bool(forKey: Key.revealed) && defaults.bool(forKey: Key.enabled)
        for key in ["LabsAccess.challenge", "LabsAccess.unlockCode", "LabsAccess.latestTime"] {
            defaults.removeObject(forKey: key)
        }
        if !isRevealed { defaults.removeObject(forKey: Key.enabled) }
    }

    var isMultiServerLabAvailable: Bool { isRevealed && isMultiServerEnabled }

    func reveal() {
        isRevealed = true
        defaults.set(true, forKey: Key.revealed)
    }

    func hide() {
        setMultiServerEnabled(false)
        isRevealed = false
        defaults.removeObject(forKey: Key.revealed)
    }

    func setMultiServerEnabled(_ enabled: Bool) {
        guard isRevealed else { return }
        isMultiServerEnabled = enabled
        defaults.set(enabled, forKey: Key.enabled)
        if !enabled { multiServerLabPresenter = nil }
    }

    func presentMultiServerLab(from presenter: UUID) {
        guard isMultiServerLabAvailable else { return }
        multiServerLabPresenter = presenter
    }

    func dismissMultiServerLab(from presenter: UUID) {
        if multiServerLabPresenter == presenter { multiServerLabPresenter = nil }
    }
}
