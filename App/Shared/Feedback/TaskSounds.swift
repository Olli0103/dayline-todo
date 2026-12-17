import AVFoundation
import SwiftUI

enum FeedbackPreference {
    static let sound = "feedback.sounds"
    static let haptics = "feedback.haptics"
    static let tone = "feedback.completionTone"
}

/// The sounds that answer completing, reopening and moving a task.
///
/// The audio work runs on a serial queue of its own, never on the main thread: loading a
/// sound, setting the audio session's category and starting a player each wait for the
/// system's audio server, and on a simulator whose audio was stuck that took 30 s, with the
/// app frozen for as long (WP-16). The queue keeps the sounds and stops in the order they
/// were asked for.
@MainActor
final class TaskSounds {
    static let shared = TaskSounds()

    enum Sound: String {
        case iris = "Iris"
        case cork = "Kork"
        case pearl = "Perle"
        case plus = "Plus"
        case reopen = "Zurueck"
        case tomorrow = "Morgen"
        case finished = "Feierabend"
    }

    private let output: any TaskSoundOutput
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "TaskSounds", qos: .userInitiated)

    init(output: any TaskSoundOutput = SystemTaskSoundOutput(), defaults: UserDefaults = .standard) {
        self.output = output
        self.defaults = defaults
    }

    func stop() {
        let output = output
        queue.async { output.stop() }
    }

    func play(_ sound: Sound? = nil) {
        guard
            defaults.object(forKey: FeedbackPreference.sound) == nil || defaults.bool(forKey: FeedbackPreference.sound)
        else { return }
        let cue = sound ?? Sound(rawValue: defaults.string(forKey: FeedbackPreference.tone) ?? "") ?? .iris
        let output = output
        queue.async { output.play(cue) }
    }

    /// Returns once the sounds and stops asked for so far have reached the audio system.
    func finishPending() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
    }
}

/// What makes the sounds: the system's audio, or a stand-in in tests. ``TaskSounds`` calls it
/// only on its serial queue.
protocol TaskSoundOutput: Sendable {
    func play(_ sound: TaskSounds.Sound)
    func stop()
}

/// The bundled sounds through AVFoundation. Its players are only touched on the serial queue
/// of ``TaskSounds``, which is what makes it safe to send.
final class SystemTaskSoundOutput: TaskSoundOutput, @unchecked Sendable {
    private var players: [TaskSounds.Sound: AVAudioPlayer] = [:]
    private var current: AVAudioPlayer?

    func stop() {
        current?.stop()
    }

    func play(_ sound: TaskSounds.Sound) {
        if players[sound] == nil {
            guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "wav") else { return }
            players[sound] = try? AVAudioPlayer(contentsOf: url)
        }
        guard let player = players[sound] else { return }
        #if os(iOS)
        // Mix UI sounds with other apps, respecting the Ring/Silent switch.
        let session = AVAudioSession.sharedInstance()
        guard session.category == .soloAmbient || session.category == .ambient else { return }
        if session.category != .ambient {
            do { try session.setCategory(.ambient) } catch { return }
        }
        #endif
        stop()
        player.currentTime = 0
        player.play()
        current = player
    }
}

struct FeedbackSettings: View {
    @AppStorage(FeedbackPreference.sound) private var sound = true
    @AppStorage(FeedbackPreference.haptics) private var haptics = true
    @AppStorage(FeedbackPreference.tone) private var tone = TaskSounds.Sound.iris

    var body: some View {
        Section {
            Toggle(isOn: $sound) { Text("App sounds", tableName: "Settings") }
                .onChange(of: sound) { _, enabled in
                    if enabled { TaskSounds.shared.play(tone) } else { TaskSounds.shared.stop() }
                }
                .accessibilityIdentifier("settings-app-sounds")
            Picker(selection: $tone) {
                Text("Iris", tableName: "Settings").tag(TaskSounds.Sound.iris)
                Text("Cork", tableName: "Settings").tag(TaskSounds.Sound.cork)
                Text("Pearl", tableName: "Settings").tag(TaskSounds.Sound.pearl)
            } label: {
                Text("Completion sound", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-completion-tone")
            .disabled(!sound)
            .onChange(of: tone) { _, value in TaskSounds.shared.play(value) }
            Toggle(isOn: $haptics) { Text("Haptic feedback", tableName: "Settings") }
                .accessibilityIdentifier("settings-task-haptics")
        } header: {
            Text("Feedback", tableName: "Settings")
        }
    }
}
