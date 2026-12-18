import Foundation
import OpenTodoExtensionBridge
import Testing
@testable import OpenTodoWatch

// Audit G-20: the Watch's New Task control opens dictation through a request in the Watch's
// App Group folder (WatchNewTaskIntent), which the Watch app takes once, while it is fresh.
// Audit R4: in the app's own process the request is handed over directly, also without an App
// Group; where it reaches nothing, the control fails instead of opening the app silently.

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

    @Test("The control's intent run in the app's process opens dictation at once, without a file")
    func inProcess() throws {
        let previous = WatchAppGroup.openRequested
        defer { WatchAppGroup.openRequested = previous }
        let requests = WatchQuickAddRequests(container: folder) { referenceNow }
        requests.start()
        let route = try SharedOpenRequestHandoff.hand(
            SharedOpenRequest(place: .quickAdd, requestedAt: referenceNow),
            inProcess: WatchAppGroup.openRequested, container: folder)
        #expect(route == .inProcess)
        #expect(requests.take())
        requests.check()
        #expect(!requests.isPending, "Nothing was left in the folder to open dictation again")
    }

    @Test("Audit R4: without the Watch's App Group, the app's process still opens dictation")
    func inProcessWithoutAppGroup() throws {
        let previous = WatchAppGroup.openRequested
        defer { WatchAppGroup.openRequested = previous }
        let requests = WatchQuickAddRequests(container: nil) { referenceNow }
        requests.start()
        _ = try SharedOpenRequestHandoff.hand(
            SharedOpenRequest(place: .quickAdd, requestedAt: referenceNow),
            inProcess: WatchAppGroup.openRequested, container: nil)
        #expect(requests.take())
    }

    @Test("Audit R4: a request left in the folder and the same tap in the app's process open dictation once")
    func folderAndProcess() throws {
        let requests = WatchQuickAddRequests(container: folder) { referenceNow }
        try folder.requestOpen(.quickAdd, at: referenceNow)
        requests.deliver(SharedOpenRequest(place: .quickAdd, requestedAt: referenceNow))
        #expect(requests.take())
        requests.check()
        #expect(!requests.take())
    }

    @Test("Audit R4: a stale request handed over in the process opens nothing")
    func staleInProcess() {
        let requests = WatchQuickAddRequests(container: folder) {
            referenceNow.addingTimeInterval(SharedOpenRequest.lifetime + 1)
        }
        requests.deliver(SharedOpenRequest(place: .quickAdd, requestedAt: referenceNow))
        #expect(!requests.isPending)
    }

    @Test("Without the Watch's App Group nothing opens from the folder, and the control says so")
    func noAppGroup() {
        let requests = WatchQuickAddRequests(container: nil) { referenceNow }
        requests.check()
        #expect(!requests.isPending)
        // In the complication extension, where the app does not run: an error, not a success.
        #expect(throws: SharedOpenRequestHandoff.Failure.noAppGroup) {
            try SharedOpenRequestHandoff.hand(
                SharedOpenRequest(place: .quickAdd, requestedAt: referenceNow), inProcess: nil, container: nil)
        }
        #expect(!String(localized: WatchNewTaskError.notHandedOver.localizedStringResource).isEmpty)
    }
}
