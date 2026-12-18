import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

@Suite("Navigation state")
struct NavigationStateTests {
    @Test("Paths, selection, search text and scroll anchors survive encoding")
    func roundTrip() {
        var state = NavigationState(selection: .projects, searchQuery: "milk")
        state.setPath([.project("p1"), .task("t1")], for: .projects)
        state.setPath([.task("t2")], for: .today)
        state.setScrollAnchor("t9", for: .inbox)
        state.setScrollAnchor("t3", for: .project("p1"))
        state.setScrollAnchor("t5", for: .label("l1"))

        let restored = NavigationState.decoded(from: state.encoded())
        #expect(restored == state)
        #expect(restored.path(for: .projects) == [.project("p1"), .task("t1")])
        #expect(restored.path(for: .search) == [])
        #expect(restored.scrollAnchor(for: .project("p1")) == "t3")
        #expect(restored.scrollAnchor(for: .label("l1")) == "t5")
        #expect(restored.scrollAnchor(for: .label("l2")) == nil)
        #expect(restored.scrollAnchor(for: .today) == nil)
    }

    @Test("Missing or damaged data falls back to Today with empty paths")
    func fallback() {
        #expect(NavigationState.decoded(from: nil) == NavigationState())
        #expect(NavigationState.decoded(from: Data("not json".utf8)) == NavigationState())
        let otherVersion = Data(#"{"version":99,"state":{}}"#.utf8)
        #expect(NavigationState.decoded(from: otherVersion).selection == .today)
    }

    @Test("An emptied path and a cleared anchor are removed")
    func clearing() {
        var state = NavigationState()
        state.setPath([.task("t1")], for: .inbox)
        state.setPath([], for: .inbox)
        state.setScrollAnchor("t1", for: .search)
        state.setScrollAnchor(nil, for: .search)
        #expect(state == NavigationState())
    }

    @Test("List keys are distinct per project and per label")
    func listKeys() {
        #expect(ListKey.project("a").rawValue != ListKey.project("b").rawValue)
        #expect(ListKey.label("a").rawValue != ListKey.label("b").rawValue)
        // A label and a project with the same ID keep separate scroll positions.
        #expect(ListKey.label("a").rawValue != ListKey.project("a").rawValue)
        let keys: [ListKey] = [.today, .inbox, .upcoming, .projects, .search, .project("a"), .label("a"), .completed]
        #expect(Set(keys.map(\.rawValue)).count == keys.count)
    }

    @Test("Tabs in the order Inbox, Today, Upcoming, Projects, Search; opens on Today")
    func tabOrder() {
        #expect(Destination.allCases == [.inbox, .today, .upcoming, .projects, .search])
        #expect(NavigationState().selection == .today)
    }

    @Test("State stored before the Upcoming tab (version 1) starts fresh")
    func versionOneResets() {
        let stored = Data(
            #"{"version":1,"state":{"selection":"projects","paths":[],"searchQuery":"milk","scrollAnchors":{}}}"#
                .utf8)
        #expect(NavigationState.decoded(from: stored) == NavigationState())

        var upcoming = NavigationState(selection: .upcoming)
        upcoming.setPath([.task("t1")], for: .upcoming)
        upcoming.setScrollAnchor("t1", for: .upcoming)
        #expect(NavigationState.decoded(from: upcoming.encoded()) == upcoming)
    }
}

@Suite("List phase and status banner")
struct ListStateTests {
    let synced = RepositoryStatus(lastSyncedAt: Date(timeIntervalSince1970: 1_000))

    @Test("Placeholders until the first snapshot; rows once there are any")
    func loadingAndContent() {
        #expect(ListPhase(hasLoaded: false, isEmpty: true, status: synced) == .loading)
        #expect(ListPhase(hasLoaded: true, isEmpty: false, status: nil) == .content)
        #expect(ListPhase(hasLoaded: true, isEmpty: false, status: RepositoryStatus(isOffline: true)) == .content)
    }

    @Test("An empty list is only empty once the local copy has synced")
    func emptyNeedsSync() {
        #expect(ListPhase(hasLoaded: true, isEmpty: true, status: synced) == .empty)
        #expect(ListPhase(hasLoaded: true, isEmpty: true, status: nil) == .loading)
        #expect(ListPhase(hasLoaded: true, isEmpty: true, status: RepositoryStatus()) == .loading)
    }

    @Test("Offline without a local copy is unavailable, never a misleading empty list")
    func offlineWithoutCache() {
        #expect(
            ListPhase(hasLoaded: true, isEmpty: true, status: RepositoryStatus(isOffline: true))
                == .unavailable(.offline))
        let tunnel = RepositoryStatus(isOffline: true, lastError: .tunnelUnavailable())
        #expect(ListPhase(hasLoaded: true, isEmpty: true, status: tunnel) == .unavailable(.tunnelUnavailable()))
        let denied = RepositoryStatus(lastError: .accessDenied())
        #expect(ListPhase(hasLoaded: true, isEmpty: true, status: denied) == .unavailable(.accessDenied()))
    }

    @Test(
        "Without a local copy, an error that needs a sign-in leaves Sign in again to the gate (issue #123)",
        arguments: [AppError.accessExpired, .accessGate, .expired, .unauthorized, .insufficientScope])
    func waitingForSignIn(_ error: AppError) {
        for isOffline in [false, true] {
            let status = RepositoryStatus(isOffline: isOffline, lastError: error)
            #expect(ListPhase(hasLoaded: true, isEmpty: true, status: status) == .waitingForSignIn)
        }
        // A local copy is still shown as it is; the gate's banner sits above it.
        let cached = RepositoryStatus(lastSyncedAt: Date(timeIntervalSince1970: 1_000), lastError: error)
        #expect(ListPhase(hasLoaded: true, isEmpty: true, status: cached) == .empty)
        #expect(ListPhase(hasLoaded: true, isEmpty: false, status: cached) == .content)
        #expect(ListPhase(hasLoaded: false, isEmpty: true, status: cached) == .loading)
    }

    @Test("No banner while everything is fine or the error is transient and online")
    func noBanner() {
        #expect(StatusBanner(nil) == nil)
        #expect(StatusBanner(synced) == nil)
        #expect(StatusBanner(RepositoryStatus(pendingChangeCount: 3, lastError: .timeout())) == nil)
    }

    @Test("Failed changes come first and carry the error")
    func failedFirst() {
        let status = RepositoryStatus(isOffline: true, failedChangeCount: 2, lastError: .server(statusCode: 500))
        #expect(StatusBanner(status) == .notSynced(failedChanges: 2, error: .server(statusCode: 500)))
    }

    @Test("Offline shows last sync and pending changes; a down server is worded differently")
    func offlineAndUnreachable() {
        let date = Date(timeIntervalSince1970: 5_000)
        #expect(
            StatusBanner(RepositoryStatus(isOffline: true, pendingChangeCount: 2, lastSyncedAt: date))
                == .offline(lastSyncedAt: date, pendingChanges: 2))
        let down = RepositoryStatus(isOffline: true, pendingChangeCount: 1, lastSyncedAt: date,
                                    lastError: .tunnelUnavailable())
        #expect(StatusBanner(down) == .serverUnreachable(lastSyncedAt: date, pendingChanges: 1))
    }

    @Test("A certificate problem is named, although it is tried again by itself; it is never \"offline\"")
    func certificate() {
        #expect(AppError.certificate.isTransient)
        let status = RepositoryStatus(pendingChangeCount: 1, lastError: .certificate)
        #expect(StatusBanner(status) == .needsAttention(.certificate))
    }

    @Test("Errors that need the user, such as an expired token, ask for attention")
    func needsAttention() {
        #expect(StatusBanner(RepositoryStatus(lastError: .expired)) == .needsAttention(.expired))
        #expect(StatusBanner(RepositoryStatus(lastError: .accessGate)) == .needsAttention(.accessGate))
    }

    @Test("An update can be retried even when no task has failed")
    func retryAfterServerUpdate() {
        let version = AppError.contract(serverVersion: "1.5.0", minimumVersion: "1.6.0")
        #expect(StatusBanner(RepositoryStatus(pendingChangeCount: 1, lastError: version))?.offersRetry == true)
        #expect(StatusBanner.needsAttention(.contract(minimumVersion: "1.6.0")).offersRetry)
        #expect(StatusBanner.notSynced(failedChanges: 1, error: nil).offersRetry)
        #expect(!StatusBanner.needsAttention(.expired).offersRetry)
        #expect(!StatusBanner.needsAttention(.contract()).offersRetry)
        #expect(!StatusBanner.offline(lastSyncedAt: nil, pendingChanges: 1).offersRetry)
    }
}
