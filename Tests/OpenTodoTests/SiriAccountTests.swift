import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// What Siri says when an intent finds no tasks to work on (December 2026 audit, D-3). A
/// signed-in account whose data can't be opened yet (its database failed to open, or the
/// account list is unreadable before the first unlock after a restart) is not "signed
/// out": Siri says the tasks can't be opened right now instead of asking the user to sign
/// in. Every bridge here is the test's own, never the app's.
@Suite("Siri without the account's data")
@MainActor
struct SiriAccountTests {
    @Test func signedOutAsksToSignIn() async {
        let bridge = QuickAddIntentBridge()
        bridge.isAccountDataPending = { false }
        await #expect(throws: TaskIntentError.signedOut) { try await bridge.requiredTarget() }
    }

    @Test func pendingDataIsNotSignedOut() async {
        let bridge = QuickAddIntentBridge()
        bridge.isAccountDataPending = { true }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await bridge.requiredTarget() }
    }

    /// Fixture data and previews: the app never says the data is pending.
    @Test func withoutAnAccountItIsSignedOut() async {
        let bridge = QuickAddIntentBridge()
        await #expect(throws: TaskIntentError.signedOut) { try await bridge.requiredTarget() }
    }

    /// The intent waits for a database that is still opening, then works on it.
    @Test func openedDataIsUsed() async throws {
        let bridge = QuickAddIntentBridge()
        let repository = FixtureRepository(projects: [], tasks: [])
        let owner = RouteOwner.demo
        // Pending until the database is open, as `AccountSession.isAccountDataPending`.
        bridge.isAccountDataPending = { [unowned bridge] in bridge.intentTarget == nil }
        bridge.waitForAccount = { [unowned bridge] in bridge.follow(repository, owner: owner) }
        let target = try await bridge.requiredTarget()
        #expect(target.owner == owner)
        #expect(target.repository as? FixtureRepository === repository)
    }

    @Test func pendingDataSaysWhatToDo() {
        let text = String(localized: TaskIntentError.accountUnavailable.localizedStringResource)
        #expect(!text.isEmpty)
        #expect(text != String(localized: TaskIntentError.signedOut.localizedStringResource))
    }
}
