import Foundation
import Testing
@testable import OpenTodoExtensionBridge

// Audit R4: the New Task controls (`QuickAddControlIntent`, `WatchNewTaskIntent`) wrote their
// request with `try?` into an App Group folder that may be missing or unwritable, and opened
// the app as if it had worked: the app came to the front without Quick Add, and nobody said
// why. They now hand it over directly in the app's process, write it otherwise, and fail
// visibly when neither works.

@Suite("New Task control: handing the request to the app")
@MainActor
struct SharedOpenRequestHandoffTests {
    private let request = SharedOpenRequest(place: .quickAdd, requestedAt: referenceNow)

    @Test("Without an App Group and outside the app's process, it fails instead of opening the app")
    func missingAppGroup() {
        #expect(throws: SharedOpenRequestHandoff.Failure.noAppGroup) {
            try SharedOpenRequestHandoff.hand(request, inProcess: nil, container: nil)
        }
    }

    @Test("A folder that can't be written fails, and leaves no request behind")
    func unwritableFolder() throws {
        // A file where the folder should be: nothing can be written into it, also as root.
        let blocked = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenRequestHandoff-\(UUID().uuidString)")
        try Data().write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let container = SharedContainer(url: blocked)
        #expect(throws: SharedOpenRequestHandoff.Failure.notWritten) {
            try SharedOpenRequestHandoff.hand(request, inProcess: nil, container: container)
        }
        #expect(container.takeOpenRequest(now: referenceNow) == nil)
    }

    @Test("In the app's process the app gets it directly, without an App Group and without a file")
    func inProcess() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        for container in [nil, folder.container] {
            var received: [SharedOpenRequest] = []
            let route = try SharedOpenRequestHandoff.hand(
                request, inProcess: { received.append($0) }, container: container)
            #expect(route == .inProcess)
            #expect(received == [request])
        }
        #expect(folder.container.takeOpenRequest(now: referenceNow) == nil, "Nothing could open Quick Add again")
    }

    @Test("In an extension's process it goes into the folder, where the app takes it once")
    func appGroup() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let route = try SharedOpenRequestHandoff.hand(request, inProcess: nil, container: folder.container)
        #expect(route == .appGroup)
        #expect(folder.container.takeOpenRequest(now: referenceNow.addingTimeInterval(5)) == request)
        #expect(folder.container.takeOpenRequest(now: referenceNow.addingTimeInterval(6)) == nil)
    }
}
