import Foundation
import Synchronization

/// A ``CredentialStore`` in memory: tests, previews and the Linux build. Items are kept
/// encoded, as in the Keychain, so a test catches a credential that does not round-trip.
public final class InMemoryCredentialStore: CredentialStore {
    private let items = Mutex<[String: Data]>([:])
    /// When set, every call fails with this error (tests of a locked device).
    private let failure = Mutex<CredentialStoreError?>(nil)

    public init() {}

    /// Makes every later call fail with `error`, or work again with `nil`.
    public func setFailure(_ error: CredentialStoreError?) {
        failure.withLock { $0 = error }
    }

    /// The number of stored items (tests: "nothing left after sign-out").
    public var itemCount: Int { items.withLock { $0.count } }

    public func credential(
        _ kind: CredentialKind, for account: AccountID
    ) throws(CredentialStoreError) -> StoredCredential? {
        try check()
        guard let data = items.withLock({ $0[CredentialItemName.account(account, kind)] }) else { return nil }
        return try CredentialItemName.decode(data)
    }

    public func setCredential(
        _ credential: StoredCredential, _ kind: CredentialKind, for account: AccountID
    ) throws(CredentialStoreError) {
        try check()
        let data = try CredentialItemName.encode(credential)
        items.withLock { $0[CredentialItemName.account(account, kind)] = data }
    }

    public func removeCredential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) {
        try check()
        _ = items.withLock { $0.removeValue(forKey: CredentialItemName.account(account, kind)) }
    }

    public func accountsWithCredentials() throws(CredentialStoreError) -> Set<AccountID> {
        try check()
        let names = items.withLock { Array($0.keys) }
        return Set(names.compactMap { CredentialItemName.parse($0)?.0 })
    }

    private func check() throws(CredentialStoreError) {
        if let error = failure.withLock({ $0 }) { throw error }
    }
}
