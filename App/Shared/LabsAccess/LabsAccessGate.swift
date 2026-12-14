import Foundation
import Observation

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Whether this installation may see Labs: experimental features for testers the owner
/// chose (docs/labs-access.md).
///
/// A build is provisioned with the owner's public key (``LabsPublicKey``). Tapping the
/// version in Settings › About five times reveals this installation's request code; the
/// owner signs an unlock code for it, offline, and the app checks the signature here, with
/// no network. The stored unlock code is checked again at every launch and whenever the
/// time matters, so editing the app's preferences opens nothing.
///
/// It fails closed: a build without a key (every build from a clean clone) has no Labs,
/// reveals nothing and writes nothing; a code that is malformed, signed by someone else,
/// made for another installation or past its expiry locks.
///
/// One gate for the app (``shared``): the Settings pages and the lab views read the same
/// state, and it names the one view that may present the Multi-Server Lab.
@MainActor
@Observable
final class LabsAccessGate {
    static let shared = LabsAccessGate(
        publicKey: LabsPublicKey(
            configuration: (Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey) as? String) ?? ""),
        defaults: .standard,
        observesAppActivation: true)

    /// The Info.plist key of the owner's public key; empty in a build without Labs.
    nonisolated static let infoDictionaryKey = "DaylineLabsPublicKey"

    enum Access: Equatable {
        case locked
        case unlocked(expires: Date, features: LabsFeatures)
    }

    /// Why an unlock code was refused, or why access ended.
    enum Refusal: Equatable {
        /// Not a whole unlock code.
        case malformed
        /// Not signed by the owner, or signed for another installation.
        case notForThisInstallation
        /// Past its expiry.
        case expired
    }

    private enum Key {
        static let challenge = "LabsAccess.challenge"
        static let unlockCode = "LabsAccess.unlockCode"
        static let multiServerEnabled = "LabsAccess.multiServerEnabled"
        static let latestTime = "LabsAccess.latestTime"
    }

    private(set) var access: Access = .locked
    /// Whether the Labs section shows while locked: after five taps on the version, until
    /// the app quits, and after access expired while the app ran.
    private(set) var isRevealed = false
    /// Why access ended by itself; shown until the next attempt.
    private(set) var notice: Refusal?
    /// This installation's request code; `nil` until Labs was revealed here once.
    private(set) var challenge: LabsChallenge?
    /// The tester's switch for the Multi-Server Lab. Counts only while unlocked.
    private(set) var isMultiServerEnabled = false
    /// The view presenting the Multi-Server Lab, if any: at most one at a time.
    private(set) var multiServerLabPresenter: UUID?

    private let publicKey: LabsPublicKey?
    private let defaults: UserDefaults
    private let now: () -> Date
    private var expiryTask: Task<Void, Never>?
    private var activationObserver: (any NSObjectProtocol)?

    init(
        publicKey: LabsPublicKey?, defaults: UserDefaults, now: @escaping () -> Date = Date.init,
        observesAppActivation: Bool = false
    ) {
        self.publicKey = publicKey
        self.defaults = defaults
        self.now = now
        // Without a key nothing is read, shown or written.
        guard publicKey != nil else { return }
        challenge = defaults.string(forKey: Key.challenge).flatMap(LabsChallenge.init(text:))
        isMultiServerEnabled = defaults.bool(forKey: Key.multiServerEnabled)
        refresh()
        if observesAppActivation {
            observeAppActivation()
        }
    }

    /// Whether this build has Labs at all.
    var isProvisioned: Bool { publicKey != nil }

    var isUnlocked: Bool { access != .locked }

    /// Whether the code in use grants the Multi-Server Lab.
    var grantsMultiServer: Bool {
        if case let .unlocked(_, features) = access { features.contains(.multiServer) } else { false }
    }

    /// The Multi-Server Lab may show and work: unlocked, granted and switched on. What
    /// lab code checks before it does anything.
    var isMultiServerLabAvailable: Bool { grantsMultiServer && isMultiServerEnabled }

    /// Five taps on the version: shows the Labs section and makes the request code.
    func reveal() {
        guard isProvisioned else { return }
        if challenge == nil {
            let challenge = LabsChallenge.random()
            defaults.set(challenge.text, forKey: Key.challenge)
            self.challenge = challenge
        }
        isRevealed = true
    }

    /// Tries an unlock code the tester entered; `nil` when it unlocked.
    @discardableResult
    func unlock(with text: String) -> Refusal? {
        notice = nil
        guard let publicKey, let challenge else { return .notForThisInstallation }
        guard let code = LabsUnlockCode(text: text) else { return .malformed }
        guard code.isSigned(for: challenge, by: publicKey) else { return .notForThisInstallation }
        guard code.expires > currentTime() else { return .expired }
        defaults.set(code.text, forKey: Key.unlockCode)
        refresh()
        return isUnlocked ? nil : .notForThisInstallation
    }

    /// Locks Labs again on this installation: forgets the unlock code and the switches and
    /// closes the lab. The request code stays, so the same code can unlock again until it
    /// expires.
    func lock() {
        guard isProvisioned else { return }
        defaults.removeObject(forKey: Key.unlockCode)
        defaults.removeObject(forKey: Key.multiServerEnabled)
        isMultiServerEnabled = false
        isRevealed = false
        notice = nil
        refresh()
    }

    func setMultiServerEnabled(_ isEnabled: Bool) {
        guard grantsMultiServer else { return }
        isMultiServerEnabled = isEnabled
        defaults.set(isEnabled, forKey: Key.multiServerEnabled)
        if !isEnabled {
            multiServerLabPresenter = nil
        }
    }

    /// Makes `presenter` the one view that shows the Multi-Server Lab; another view's lab
    /// closes. `false` when the lab is not available.
    @discardableResult
    func presentMultiServerLab(from presenter: UUID) -> Bool {
        refresh()
        guard isMultiServerLabAvailable else { return false }
        multiServerLabPresenter = presenter
        return true
    }

    /// `presenter` closed its lab. Another view's lab stays.
    func dismissMultiServerLab(from presenter: UUID) {
        if multiServerLabPresenter == presenter {
            multiServerLabPresenter = nil
        }
    }

    /// Checks the stored unlock code against the key, this installation and the time. Runs
    /// at launch, when the app becomes active, at the expiry and before the lab opens.
    func refresh() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let publicKey, let stored = defaults.string(forKey: Key.unlockCode) else {
            setLocked()
            return
        }
        guard let challenge, let code = LabsUnlockCode(text: stored), code.isSigned(for: challenge, by: publicKey)
        else {
            defaults.removeObject(forKey: Key.unlockCode)
            setLocked()
            return
        }
        let time = currentTime()
        guard code.expires > time else {
            defaults.removeObject(forKey: Key.unlockCode)
            setLocked()
            // Say why the features went away, with the request code for a new unlock code.
            notice = .expired
            isRevealed = true
            return
        }
        let unlocked = Access.unlocked(expires: code.expires, features: code.features)
        if access != unlocked {
            access = unlocked
        }
        if !isMultiServerLabAvailable {
            multiServerLabPresenter = nil
        }
        scheduleExpiry(after: code.expires.timeIntervalSince(time))
    }

    private func setLocked() {
        if access != .locked {
            access = .locked
        }
        multiServerLabPresenter = nil
    }

    /// The time, never earlier than the latest this installation has seen while a code was
    /// stored: setting the clock back does not bring an expired code back.
    private func currentTime() -> Date {
        let latest = Date(timeIntervalSince1970: defaults.double(forKey: Key.latestTime))
        let time = now()
        guard time > latest else { return latest }
        defaults.set(time.timeIntervalSince1970, forKey: Key.latestTime)
        return time
    }

    private func scheduleExpiry(after interval: TimeInterval) {
        expiryTask = Task { [weak self] in
            // A moment past the expiry, so the check that follows sees it.
            try? await Task.sleep(for: .seconds(interval + 0.5))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// A sleeping device does not count a task's sleep reliably, so the code is checked
    /// again whenever the app comes to the front.
    private func observeAppActivation() {
        #if os(iOS)
        let name = UIApplication.didBecomeActiveNotification
        #else
        let name = NSApplication.didBecomeActiveNotification
        #endif
        activationObserver = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
}
