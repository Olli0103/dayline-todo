import AVFoundation
import SwiftUI

enum FeedbackPreference {
    static let sound = "feedback.sounds"
    static let haptics = "feedback.haptics"
    static let tone = "feedback.completionTone"
}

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

    private var players: [Sound: AVAudioPlayer] = [:]
    private var current: AVAudioPlayer?

    func stop() {
        current?.stop()
    }

    func play(_ sound: Sound? = nil) {
        let defaults = UserDefaults.standard
        guard
            defaults.object(forKey: FeedbackPreference.sound) == nil || defaults.bool(forKey: FeedbackPreference.sound)
        else { return }
        let cue = sound ?? Sound(rawValue: defaults.string(forKey: FeedbackPreference.tone) ?? "") ?? .iris
        if players[cue] == nil {
            guard let url = Bundle.main.url(forResource: cue.rawValue, withExtension: "wav") else { return }
            players[cue] = try? AVAudioPlayer(contentsOf: url)
        }
        guard let player = players[cue] else { return }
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
