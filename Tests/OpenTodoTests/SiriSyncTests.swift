import Foundation
import OpenTodoFeatures
import Testing
@testable import OpenTodo

/// A change made through Siri, a Shortcut or a notification's button is sent by an
/// automatic sync (``AppIntentBridge/syncAfterWrite()``), never by the user's own sync
/// request: while the server asked to wait (`Retry-After`), it sends nothing (December
/// 2026 audit, rest of WP-04). The bridge here is the test's own, never the app's.
@Suite("Sync after a write from Siri")
@MainActor
struct SiriSyncTests {
    /// A sync whose server asked to wait: the user's own request goes through at once,
    /// an automatic one waits (`SyncEngine`'s rule, tested in OpenTodoSync).
    private final class WaitingSync: IntentSync {
        let isAttached = true
        private(set) var requests: [Bool] = []
        private(set) var sent = 0
        let calls: AsyncStream<Void>
        private let call: AsyncStream<Void>.Continuation

        init() {
            (calls, call) = AsyncStream.makeStream()
        }

        func refresh(manual: Bool) async {
            requests.append(manual)
            if manual { sent += 1 }
            call.yield()
        }
    }

    @Test func writeDuringServerWaitSendsNothing() async {
        let bridge = AppIntentBridge()
        let sync = WaitingSync()
        bridge.sync = sync
        bridge.syncAfterWrite()
        var calls = sync.calls.makeAsyncIterator()
        _ = await calls.next()
        #expect(sync.requests == [false])
        #expect(sync.sent == 0)
    }

    #if os(iOS)
    @MainActor
    private final class HeldSync: IntentSync {
        let isAttached = true
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let finished = AsyncStream<Bool>.makeStream()

        func refresh(manual: Bool) async {
            #expect(!manual)
            started.continuation.finish()
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
            finished.continuation.yield(Task.isCancelled)
        }
    }

    @MainActor
    private final class Grant {
        var expire: (@MainActor @Sendable () -> Void)?
        var ended: [Int] = []
        var system: BackgroundFlush.System {
            .init(
                begin: {
                    self.expire = $0
                    return 73
                }, end: { self.ended.append($0) })
        }
    }

    @Test("An expiring Shortcut releases its sync request and ends its grant once", .timeLimit(.minutes(1)))
    func shortcutExpires() async throws {
        let bridge = AppIntentBridge()
        let grant = Grant()
        let sync = HeldSync()
        bridge.backgroundTime = grant.system
        bridge.sync = sync
        bridge.syncAfterWrite()
        var started = sync.started.stream.makeAsyncIterator()
        _ = await started.next()
        let expire = try #require(grant.expire)
        expire()
        #expect(grant.ended == [73])
        sync.release.continuation.finish()
        var finished = sync.finished.stream.makeAsyncIterator()
        #expect(await finished.next() == true)
        expire()
        #expect(grant.ended == [73])
    }
    #endif
}
