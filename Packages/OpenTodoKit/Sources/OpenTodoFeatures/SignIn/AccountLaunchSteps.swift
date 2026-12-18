import Foundation

#if canImport(os)
import os
#endif

/// A step of the account store that a launch waits for before its first window can show
/// the account (audit R8): ``AccountManager`` reads the account list, marks the data
/// directory, checks the current account's credentials and deletes what is left over,
/// and the session reads the credentials for the account's client.
package enum AccountLaunchStep: String, CaseIterable, Sendable {
    /// Reading the account list (``AccountRegistry/load()``).
    case registry
    /// Marking the data directory as excluded from backups.
    case backupExclusion
    /// Reading the open account's credentials from the ``CredentialStore`` (the Keychain).
    case credentials
    /// Discarding accounts an earlier build left behind, finishing sign-outs on record and
    /// deleting credentials and data folders of accounts that are not on the list.
    case cleanup
}

/// Times the ``AccountLaunchStep``s. Each step is a signpost interval for Instruments,
/// in the subsystem and category of the app's launch signposts (`OpenTodo`, `Performance`;
/// App/Shared/LaunchSignpost.swift), so a trace splits `LaunchAccounts` into these steps.
/// The launch measurement also records how long each one took. The names carry no data:
/// nothing about the account, its server or its credentials.
package struct AccountLaunchSteps: Sendable {
    /// Signposts only: the app.
    package static let signposts = AccountLaunchSteps(record: nil)

    private let record: (@Sendable (AccountLaunchStep, Duration) -> Void)?

    /// - Parameter record: called after each step with how long it took (the launch
    ///   measurement); `nil` records nothing.
    package init(record: (@Sendable (AccountLaunchStep, Duration) -> Void)?) {
        self.record = record
    }

    /// Runs `work` as `step`.
    func measure<T>(_ step: AccountLaunchStep, _ work: () throws -> T) rethrows -> T {
        #if canImport(os)
        let state = Self.begin(step)
        defer { Self.end(step, state) }
        #endif
        guard let record else { return try work() }
        let start = ContinuousClock.now
        defer { record(step, ContinuousClock.now - start) }
        return try work()
    }

    #if canImport(os)
    private static let signposter = OSSignposter(subsystem: "OpenTodo", category: "Performance")

    // Signpost names must be static strings.
    private static func begin(_ step: AccountLaunchStep) -> OSSignpostIntervalState {
        switch step {
        case .registry: signposter.beginInterval("AccountsRegistry")
        case .backupExclusion: signposter.beginInterval("AccountsBackupExclusion")
        case .credentials: signposter.beginInterval("AccountsCredentials")
        case .cleanup: signposter.beginInterval("AccountsCleanup")
        }
    }

    private static func end(_ step: AccountLaunchStep, _ state: OSSignpostIntervalState) {
        switch step {
        case .registry: signposter.endInterval("AccountsRegistry", state)
        case .backupExclusion: signposter.endInterval("AccountsBackupExclusion", state)
        case .credentials: signposter.endInterval("AccountsCredentials", state)
        case .cleanup: signposter.endInterval("AccountsCleanup", state)
        }
    }

    /// Runs `work`, the opening and migration of an account's database, as the interval
    /// `OpenDatabase`: the part of `LaunchToFirstList` before the first list is read.
    static func openingDatabase<T>(_ work: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval("OpenDatabase")
        defer { signposter.endInterval("OpenDatabase", state) }
        return try work()
    }
    #else
    static func openingDatabase<T>(_ work: () throws -> T) rethrows -> T { try work() }
    #endif
}
