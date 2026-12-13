import Foundation

/// Whether the Mac's ``KeychainCredentialStore`` may use the login keychain when the data
/// protection keychain refuses for a missing entitlement (security review S10).
///
/// The login keychain is file-based and has other rules: no access group, no accessibility
/// class, and deletion that a later, correctly signed build cannot see. It is a
/// convenience for a developer's build signed without a team ("Sign to Run Locally"),
/// never something a released build may fall into without anyone noticing: a mis-signed
/// release would seem to work while keeping its credentials elsewhere, and the next
/// correctly signed build would not find them.
public enum LoginKeychainFallback: Hashable, Sendable {
    /// A development build: a missing entitlement switches to the login keychain.
    case development
    /// Every other build: a missing entitlement is an error the caller gets.
    case never

    /// `errSecMissingEntitlement`: "A required entitlement isn't present."
    public static let missingEntitlementStatus: Int32 = -34018

    /// The rule of this build: ``development`` in a Debug build, ``never`` in Release (and
    /// so in every archive, TestFlight and App Store build).
    public static var buildDefault: LoginKeychainFallback {
        #if DEBUG
        forBuild(isDebug: true)
        #else
        forBuild(isDebug: false)
        #endif
    }

    /// The rule of a Debug or a Release build.
    public static func forBuild(isDebug: Bool) -> LoginKeychainFallback {
        isDebug ? .development : .never
    }

    /// Whether a call that ended with `status` on the data protection keychain is run
    /// again on the login keychain: only for a missing entitlement, and only in
    /// development.
    public func allowsLoginKeychain(after status: Int32) -> Bool {
        self == .development && status == Self.missingEntitlementStatus
    }
}

extension CredentialStoreError {
    /// The Keychain refused because the build lacks the entitlements of the data
    /// protection keychain: the build is signed wrongly (no provisioning profile), nothing
    /// the user can fix. Only a Release build on the Mac reports it
    /// (``LoginKeychainFallback``).
    public var isMissingEntitlement: Bool {
        self == .keychain(status: LoginKeychainFallback.missingEntitlementStatus)
    }
}
