import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import Testing
@testable import OpenTodoFeatures

// Audit R4: the New Task control launches the app cold. The app took the control's request
// when its scene became active, also while the account's database was still opening, and
// dropped it: Quick Add never opened, and the control had reported success. A request now
// waits for the account's data, and opens Quick Add exactly once.

private let now = Fixtures.referenceDate

@Suite("New Task control: the app opens Quick Add once")
@MainActor
struct QuickAddOpenRequestsTests {
    /// A fresh shared folder, the receiver, and how often Quick Add opened.
    @MainActor
    private final class Launch {
        let container: SharedContainer
        var opened = 0
        var time = now
        private(set) var requests: QuickAddOpenRequests!

        init() {
            container = SharedContainer(
                url: FileManager.default.temporaryDirectory
                    .appendingPathComponent("QuickAddOpenRequests-\(UUID().uuidString)", isDirectory: true))
            requests = QuickAddOpenRequests(open: { [unowned self] in opened += 1 }, now: { [unowned self] in time })
            requests.use(container)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: container.url)
        }
    }

    private var request: SharedOpenRequest { SharedOpenRequest(place: .quickAdd, requestedAt: now) }

    @Test("Cold start from the control in the widget extension: Quick Add opens once the account's data is open")
    func coldStartFromTheFolder() throws {
        let launch = Launch()
        defer { launch.cleanUp() }
        try launch.container.requestOpen(.quickAdd, at: now)
        launch.requests.accountChanged(.opening)
        launch.requests.sceneChanged(isActive: true)
        #expect(launch.opened == 0, "The database is still opening")
        launch.requests.check()
        #expect(launch.opened == 0)

        launch.time = now.addingTimeInterval(2)
        launch.requests.accountChanged(.open)
        #expect(launch.opened == 1)
        launch.requests.check()
        launch.requests.sceneChanged(isActive: false)
        launch.requests.sceneChanged(isActive: true)
        #expect(launch.opened == 1, "Exactly once")
    }

    @Test("Cold start from the control in the app's process: Quick Add opens once, before or after the scene")
    func coldStartInProcess() {
        let launch = Launch()
        defer { launch.cleanUp() }
        launch.requests.accountChanged(.opening)
        launch.requests.deliver(request)
        launch.requests.sceneChanged(isActive: true)
        #expect(launch.opened == 0)
        launch.requests.accountChanged(.open)
        #expect(launch.opened == 1)
        launch.requests.sceneChanged(isActive: true)
        launch.requests.check()
        #expect(launch.opened == 1)
    }

    @Test("A request left in the folder and the same tap handed over in the process open Quick Add once")
    func folderAndProcess() throws {
        let launch = Launch()
        defer { launch.cleanUp() }
        launch.requests.accountChanged(.open)
        try launch.container.requestOpen(.quickAdd, at: now)
        launch.requests.deliver(request)
        launch.requests.sceneChanged(isActive: true)
        launch.requests.check()
        #expect(launch.opened == 1)
        #expect(launch.container.takeOpenRequest(now: now) == nil)
    }

    @Test("A running app opens Quick Add at once, and again for the next tap")
    func running() throws {
        let launch = Launch()
        defer { launch.cleanUp() }
        launch.requests.accountChanged(.open)
        launch.requests.sceneChanged(isActive: true)
        launch.requests.deliver(request)
        #expect(launch.opened == 1)
        try launch.container.requestOpen(.quickAdd, at: now)
        launch.requests.check()
        #expect(launch.opened == 2)
        launch.requests.check()
        #expect(launch.opened == 2)
    }

    @Test("Signed out, a request is dropped: it does not open Quick Add after a later sign-in")
    func signedOut() throws {
        let launch = Launch()
        defer { launch.cleanUp() }
        try launch.container.requestOpen(.quickAdd, at: now)
        launch.requests.deliver(request)
        launch.requests.accountChanged(.signedOut)
        launch.requests.sceneChanged(isActive: true)
        launch.requests.accountChanged(.open)
        #expect(launch.opened == 0)
        #expect(launch.container.takeOpenRequest(now: now) == nil)
    }

    @Test("A request whose account's data took longer than a minute opens nothing")
    func stale() {
        let launch = Launch()
        defer { launch.cleanUp() }
        launch.requests.sceneChanged(isActive: true)
        launch.requests.deliver(request)
        launch.time = now.addingTimeInterval(SharedOpenRequest.lifetime + 1)
        launch.requests.accountChanged(.open)
        #expect(launch.opened == 0)
    }

    @Test("Without an App Group, a request handed over in the process still opens Quick Add")
    func withoutAppGroup() {
        let launch = Launch()
        launch.requests.use(nil)
        launch.requests.accountChanged(.open)
        launch.requests.sceneChanged(isActive: true)
        launch.requests.deliver(request)
        launch.requests.check()
        #expect(launch.opened == 1)
    }
}
