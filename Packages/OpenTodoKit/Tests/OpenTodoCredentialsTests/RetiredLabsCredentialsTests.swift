import Foundation
import Synchronization
import Testing
@testable import OpenTodoCredentials

/// Labs' Keychain items from earlier TestFlight builds are removed once per device (audit
/// I-10). The Keychain is a stand-in that records the services it was asked to empty.
@Suite("Retired Labs credentials")
struct RetiredLabsCredentialsTests {
    /// A defaults domain of its own per test, removed afterwards.
    private final class Defaults {
        let name = "RetiredLabsCredentialsTests.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() throws { defaults = try #require(UserDefaults(suiteName: name)) }
        deinit { defaults.removePersistentDomain(forName: name) }
    }

    /// The services the stand-in was asked to empty, and the statuses it answers in turn
    /// (the last one stays).
    private final class Keychain: Sendable {
        let calls = Mutex<[String]>([])
        let statuses: Mutex<[Int32]>

        init(_ statuses: [Int32]) { self.statuses = Mutex(statuses) }

        var cleanup: RetiredLabsCredentials {
            RetiredLabsCredentials { service in
                self.calls.withLock { $0.append(service) }
                return self.statuses.withLock { statuses in
                    statuses.count > 1 ? statuses.removeFirst() : statuses[0]
                }
            }
        }
    }

    @Test("The items are removed once; later launches don't ask the Keychain again")
    func removesOnce() throws {
        let store = try Defaults()
        let keychain = Keychain([0])
        #expect(keychain.cleanup.runOnce(defaults: store.defaults) == .removed)
        #expect(keychain.cleanup.runOnce(defaults: store.defaults) == .alreadyRemoved)
        #expect(keychain.calls.withLock { $0 } == [RetiredLabsCredentials.service])
        #expect(store.defaults.bool(forKey: RetiredLabsCredentials.removedKey))
    }

    @Test("Nothing stored counts as removed")
    func nothingStored() throws {
        let store = try Defaults()
        let keychain = Keychain([-25300])
        #expect(keychain.cleanup.runOnce(defaults: store.defaults) == .removed)
        #expect(keychain.cleanup.runOnce(defaults: store.defaults) == .alreadyRemoved)
    }

    @Test("A Keychain that can't be reached yet is tried again at the next launch")
    func lockedKeychainIsRetried() throws {
        let store = try Defaults()
        // errSecInteractionNotAllowed: launched in the background before the first unlock.
        let keychain = Keychain([-25308, 0])
        #expect(keychain.cleanup.runOnce(defaults: store.defaults) == .deferred(status: -25308))
        #expect(!store.defaults.bool(forKey: RetiredLabsCredentials.removedKey))
        #expect(keychain.cleanup.runOnce(defaults: store.defaults) == .removed)
        #expect(keychain.calls.withLock { $0.count } == 2)
    }

    @Test("Only Labs' own service is emptied, never the app's credentials")
    func onlyLabsService() {
        // The service earlier TestFlight builds gave Labs' items; the app's is "OpenTodo credentials".
        #expect(RetiredLabsCredentials.service == "Dayline Labs multi-server credentials")
    }

    #if canImport(Security)
    @Test("A Debug build keeps Labs' items: Labs still uses them there")
    func debugBuildKeepsThem() throws {
        let store = try Defaults()
        #if DEBUG
        #expect(RetiredLabsCredentials.removeInReleaseBuild(defaults: store.defaults) == nil)
        #expect(!store.defaults.bool(forKey: RetiredLabsCredentials.removedKey))
        #endif
    }
    #endif
}

#if canImport(Security)
/// The real Keychain. Opt-in like ``KeychainCredentialStoreTests`` (`OPENTODO_KEYCHAIN_TESTS=1`).
@Suite(
    "Retired Labs credentials (Keychain)",
    .enabled(if: ProcessInfo.processInfo.environment["OPENTODO_KEYCHAIN_TESTS"] == "1"),
    .serialized)
struct RetiredLabsCredentialsKeychainTests {
    @Test("Every item of the service goes, whatever its account; another service stays")
    func removesEveryItemOfTheService() throws {
        let retiredService = "OpenTodo retired tests \(UUID().uuidString)"
        let retired = KeychainCredentialStore(service: retiredService, loginKeychainFallback: .never)
        let kept = KeychainCredentialStore(
            service: "OpenTodo kept tests \(UUID().uuidString)", loginKeychainFallback: .never)
        let first = AccountID(rawValue: "retired-1")
        let second = AccountID(rawValue: "retired-2")
        let token = StoredCredential(value: "ot_test-token-not-real")
        defer {
            try? retired.removeAll(for: first)
            try? retired.removeAll(for: second)
            try? kept.removeAll(for: first)
        }
        do {
            try retired.setCredential(token, .openTodoToken, for: first)
        } catch {
            // An unsigned test run has no data protection keychain; nothing to remove there.
            let failure: any Error = error
            if (failure as? CredentialStoreError)?.isMissingEntitlement == true { return }
            throw failure
        }
        try retired.setCredential(token, .accessToken, for: second)
        try kept.setCredential(token, .openTodoToken, for: first)

        #expect(RetiredLabsCredentials.deleteEveryItem(of: retiredService) == 0)
        #expect(try retired.accountsWithCredentials().isEmpty)
        #expect(try kept.accountsWithCredentials() == [first])
    }
}
#endif
