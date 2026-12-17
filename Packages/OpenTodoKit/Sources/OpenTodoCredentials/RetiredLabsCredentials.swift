import Foundation

#if canImport(Security)
import Security
#endif

/// The Keychain items that Multi-Server Labs left on devices that ran an earlier TestFlight
/// build (docs/labs-access.md, "Devices that used Labs in an earlier TestFlight build";
/// audit I-10).
///
/// Labs exists in Debug builds only. A Release build never reads Labs' items, so without
/// this they would stay in the Keychain for good. A Release build therefore removes every
/// item of Labs' service once per device, whichever account it belongs to, and records that
/// in the app's defaults. Labs' service is its own (``service``): the app's credentials
/// ("OpenTodo credentials") are never touched. A Debug build keeps the items, because Labs
/// still uses them there.
///
/// When the Keychain cannot be reached yet (a launch in the background before the first
/// unlock), nothing is recorded and the next launch tries again.
public struct RetiredLabsCredentials: Sendable {
    /// The service attribute of Labs' items, apart from the app's own so that neither
    /// account manager removes the other's credentials.
    public static let service = "Dayline Labs multi-server credentials"
    /// The key in the app's defaults that records the removal.
    public static let removedKey = "OpenTodoRetiredLabsCredentialsRemoved"

    /// What a run did.
    public enum Outcome: Equatable, Sendable {
        /// The items were removed, or there were none.
        case removed
        /// An earlier launch removed them already; the Keychain was not asked.
        case alreadyRemoved
        /// The Keychain refused with this status; the next launch tries again.
        case deferred(status: Int32)
    }

    /// `errSecSuccess`.
    static let success: Int32 = 0
    /// `errSecItemNotFound`: nothing of Labs is stored, which counts as removed.
    static let itemNotFound: Int32 = -25300

    private let removeService: @Sendable (String) -> Int32

    /// - Parameter removeService: deletes every item of the given service and returns the
    ///   Keychain's status (`SecItemDelete`).
    public init(removeService: @escaping @Sendable (String) -> Int32) {
        self.removeService = removeService
    }

    /// Removes Labs' items unless `defaults` records that it happened already.
    @discardableResult
    public func runOnce(defaults: UserDefaults) -> Outcome {
        guard !defaults.bool(forKey: Self.removedKey) else { return .alreadyRemoved }
        let status = removeService(Self.service)
        guard status == Self.success || status == Self.itemNotFound else { return .deferred(status: status) }
        defaults.set(true, forKey: Self.removedKey)
        return .removed
    }

    #if canImport(Security)
    /// Removal from the data protection keychain, where every TestFlight build kept Labs'
    /// items (``KeychainCredentialStore``: a Release build never uses the login keychain).
    public static let keychain = RetiredLabsCredentials(removeService: deleteEveryItem(of:))

    /// Deletes every generic-password item of `service` from the data protection keychain,
    /// whatever its account and access group.
    static func deleteEveryItem(of service: String) -> Int32 {
        SecItemDelete(
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecUseDataProtectionKeychain as String: true,
            ] as CFDictionary)
    }

    /// Runs ``keychain`` once per device in a Release build; a Debug build, where Labs still
    /// uses its items, does nothing and returns `nil`.
    @discardableResult
    public static func removeInReleaseBuild(defaults: UserDefaults = .standard) -> Outcome? {
        #if DEBUG
        return nil
        #else
        return keychain.runOnce(defaults: defaults)
        #endif
    }
    #endif
}
