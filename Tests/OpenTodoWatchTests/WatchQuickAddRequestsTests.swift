import Foundation
import OpenTodoExtensionBridge
import Testing
@testable import OpenTodoWatch

// Audit G-20: the Watch's New Task control opens dictation through a request in the Watch's
// App Group folder (WatchNewTaskIntent), which the Watch app takes once, while it is fresh.

@Suite("Watch New Task control")
@MainActor
struct WatchQuickAddRequestsTests {
    let folder = SharedContainer(
        url: FileManager.default.temporaryDirectory.appendingPathComponent("WatchQuickAdd-\(UUID().uuidString)"))

    @Test("A fresh request opens dictation once")
    func freshRequest() throws {
        try folder.requestOpen(.quickAdd, at: referenceNow)
        let requests = WatchQuickAddRequests(container: folder) { referenceNow.addingTimeInterval(5) }
        requests.check()
        #expect(requests.isPending)
        #expect(requests.take())
        #expect(!requests.take())
        requests.check()
        #expect(!requests.isPending)
    }

    @Test("A request older than a minute opens nothing")
    func staleRequest() throws {
        try folder.requestOpen(.quickAdd, at: referenceNow)
        let requests = WatchQuickAddRequests(container: folder) {
            referenceNow.addingTimeInterval(SharedOpenRequest.lifetime + 1)
        }
        requests.check()
        #expect(!requests.isPending)
    }

    @Test("The control's intent run in the app's process opens dictation at once")
    func inProcess() throws {
        let previous = WatchAppGroup.openRequested
        defer { WatchAppGroup.openRequested = previous }
        let requests = WatchQuickAddRequests(container: folder) { referenceNow }
        requests.start()
        try folder.requestOpen(.quickAdd, at: referenceNow)
        WatchAppGroup.openRequested?()
        #expect(requests.isPending)
    }

    @Test("Without the Watch's App Group nothing opens")
    func noAppGroup() {
        let requests = WatchQuickAddRequests(container: nil) { referenceNow }
        requests.check()
        #expect(!requests.isPending)
    }
}
