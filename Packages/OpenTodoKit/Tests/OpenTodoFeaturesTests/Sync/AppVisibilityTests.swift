import OpenTodoSync
import Testing
@testable import OpenTodoFeatures

@MainActor
@Suite("App visibility: the foreground poll stops while nobody can see the app (issue #414)")
struct AppVisibilityTests {
    let sleeper = ManualSleeper()
    let log = TargetLog()

    @Test("In front only while a scene is active and a window is visible")
    func inFront() {
        #expect(!AppVisibility().isInFront)
        #expect(AppVisibility(isSceneActive: true).isInFront)
        #expect(!AppVisibility(isSceneActive: true, isCovered: true).isInFront)
        #expect(!AppVisibility(isSceneActive: false, isCovered: true).isInFront)
    }

    @Test("A covered Mac window stops the 30 s poll, leaves the background poll, and syncs when uncovered")
    func coveredWindow() async throws {
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        var visibility = AppVisibility(isSceneActive: true)
        scheduler.setSceneActive(visibility.isInFront)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        #expect(!scheduler.backgroundPoll(), "The foreground poll runs: the background one sends nothing")

        visibility.isCovered = true
        scheduler.setSceneActive(visibility.isInFront)
        try await waitUntil { sleeper.pending.isEmpty }
        #expect(scheduler.backgroundPoll(), "Covered: the Mac's 5 min poll takes over")

        visibility.isCovered = false
        scheduler.setSceneActive(visibility.isInFront)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .foreground, .periodic, .foreground])
    }

    @Test("Covered and uncovered again while the scene is not active: nothing is sent")
    func coveredWhileInactive() async {
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        var visibility = AppVisibility(isSceneActive: false)
        for isCovered in [true, false, true] {
            visibility.isCovered = isCovered
            scheduler.setSceneActive(visibility.isInFront)
        }
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch])
        #expect(sleeper.pending.isEmpty)
    }
}
