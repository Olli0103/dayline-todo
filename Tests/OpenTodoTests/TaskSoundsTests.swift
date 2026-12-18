import Foundation
import Testing
@testable import OpenTodo

/// The completion sounds never hold up the main thread (WP-16). Loading a sound, setting the
/// audio session's category and starting a player each wait for the system's audio server;
/// on a simulator whose audio was stuck that took 30 s, and with the work on the main thread
/// the app froze for as long (a UI test on iPad failed that way).
@Suite("Task sounds")
@MainActor
struct TaskSoundsTests {
    /// Stands in for the system's audio: records what it is asked to do and whether that
    /// happened on the main thread, and while `holds` it hangs in `play` like a stuck audio
    /// server, until ``release()`` or 5 s.
    final class RecordingOutput: TaskSoundOutput, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String] = []
        private var onMainThread: [Bool] = []
        private let holds: Bool
        private let stuck = DispatchSemaphore(value: 0)

        init(holds: Bool = false) {
            self.holds = holds
        }

        var calls: [String] { lock.withLock { recorded } }
        var calledOnMainThread: [Bool] { lock.withLock { onMainThread } }

        func release() {
            stuck.signal()
        }

        func play(_ sound: TaskSounds.Sound) {
            record("play \(sound.rawValue)")
            if holds { _ = stuck.wait(timeout: .now() + 5) }
        }

        func stop() {
            record("stop")
        }

        private func record(_ call: String) {
            let isMain = Thread.isMainThread
            lock.withLock {
                recorded.append(call)
                onMainThread.append(isMain)
            }
        }
    }

    private let defaults: UserDefaults
    private let suiteName = "TaskSoundsTests-\(UUID().uuidString)"

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test("A stuck audio system doesn't hold up the main thread")
    func stuckAudioDoesNotBlock() async {
        defer { cleanUp() }
        let output = RecordingOutput(holds: true)
        let sounds = TaskSounds(output: output, defaults: defaults)
        let clock = ContinuousClock()
        let took = clock.measure { sounds.play(.iris) }
        #expect(took < .seconds(1), "play returns while the audio system hangs")
        output.release()
        await sounds.finishPending()
        #expect(output.calls == ["play Iris"])
        #expect(output.calledOnMainThread == [false])
    }

    @Test("Sounds and stops reach the audio system in the order they were asked for")
    func inOrder() async {
        defer { cleanUp() }
        let output = RecordingOutput()
        let sounds = TaskSounds(output: output, defaults: defaults)
        sounds.play(.iris)
        sounds.stop()
        sounds.play(.plus)
        await sounds.finishPending()
        #expect(output.calls == ["play Iris", "stop", "play Plus"])
        #expect(output.calledOnMainThread == [false, false, false])
    }

    @Test("Without a sound named, the chosen completion tone plays")
    func chosenTone() async {
        defer { cleanUp() }
        defaults.set(TaskSounds.Sound.cork.rawValue, forKey: FeedbackPreference.tone)
        let output = RecordingOutput()
        let sounds = TaskSounds(output: output, defaults: defaults)
        sounds.play()
        await sounds.finishPending()
        #expect(output.calls == ["play Kork"])
    }

    @Test("Nothing plays while app sounds are off")
    func soundsOff() async {
        defer { cleanUp() }
        defaults.set(false, forKey: FeedbackPreference.sound)
        let output = RecordingOutput()
        let sounds = TaskSounds(output: output, defaults: defaults)
        sounds.play(.finished)
        await sounds.finishPending()
        #expect(output.calls.isEmpty)
    }
}
