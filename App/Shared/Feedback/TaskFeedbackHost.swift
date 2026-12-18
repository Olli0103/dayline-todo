import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Quick Entry on Mac can save in a separate panel. Only a row with the new
/// locally generated ID can animate, even if it appears before the panel closes.
@Observable @MainActor
final class NewTaskArrival {
    static let shared = NewTaskArrival()
    private(set) var id: TaskID?

    func show(_ id: TaskID) {
        self.id = id
        Task {
            try? await Task.sleep(for: .milliseconds(850))
            if self.id == id { self.id = nil }
        }
    }
}

extension View {
    func taskFeedback(_ lists: TaskLists) -> some View {
        modifier(TaskFeedbackHost(lists: lists))
    }
}

@Observable @MainActor
private final class FeedbackDisplay {
    var day = false
    var animateSun = false
    var inbox = false
    var badge: TaskFeedback.Cue?
    var sequence = 0

    func receive(_ cue: TaskFeedback.Cue) {
        switch cue {
        case .completed: TaskSounds.shared.play()
        case .reopened:
            day = false
            badge = nil
            TaskSounds.shared.play(.reopen)
        case .tomorrow, .projectFinished:
            TaskSounds.shared.play(cue == .tomorrow ? .tomorrow : .finished)
            sequence += 1
            let current = sequence
            badge = cue
            Task {
                try? await Task.sleep(for: .milliseconds(840))
                if sequence == current { badge = nil }
            }
        case .dayFinished:
            day = true
            animateSun = true
            TaskSounds.shared.play(.finished)
            Task {
                try? await Task.sleep(for: .milliseconds(950))
                animateSun = false
            }
        case .inboxZero:
            inbox = true
            Task {
                try? await Task.sleep(for: .milliseconds(800))
                inbox = false
            }
        }
    }
}

private struct TaskFeedbackHost: ViewModifier {
    let lists: TaskLists
    @State private var display = FeedbackDisplay()
    @AppStorage(FeedbackPreference.haptics) private var haptics = true

    func body(content: Content) -> some View {
        content
            .environment(\.taskHapticsEnabled, haptics)
            .environment(\.arrivingTask, NewTaskArrival.shared.id)
            .environment(\.dayFinished, display.day)
            .environment(\.animateDaySun, display.animateSun)
            .environment(\.inboxEmptied, display.inbox)
            .onAppear { [display] in
                lists.undo.feedback.play = { [weak display] in display?.receive($0) }
            }
            .onChange(of: lists.today.buckets.isEmpty) { _, empty in
                if !empty { display.day = false }
            }
            .onChange(of: lists.upcoming.today) { display.day = false }
            .onChange(of: lists.inbox.tasks.isEmpty) { _, empty in
                if !empty { display.inbox = false }
            }
            .sensoryFeedback(.success, trigger: lists.undo.completionFeedbackCount) { _, _ in haptics }
            .overlay(alignment: .top) {
                if let badge = display.badge {
                    ActionBadge(project: badge != .tomorrow)
                        .id(display.sequence)
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// The short badge after Move to Tomorrow or finishing a project. Decoration, neither hit
/// nor read (the Undo toast and the list say what happened), so it sits on the opaque disc of
/// `decorationSurface(in:)`, never on glass, which marks controls (audit U1): it does not
/// look tappable, and the accent symbol keeps its contrast over any row, in light and dark,
/// with Increase Contrast (a stronger outline) and Reduce Transparency alike. With Reduce
/// Motion the symbol stands still and the badge only fades in and out.
private struct ActionBadge: View {
    let project: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var show = false

    var body: some View {
        ZStack {
            if project {
                Image(systemName: "folder.fill")
                ForEach(0..<8, id: \.self) { i in
                    Image(systemName: "star.fill")
                        .font(.system(size: 8))
                        .offset(y: reduced || show ? -27 : -14)
                        .rotationEffect(.degrees(Double(i) * 45))
                }
            } else {
                Image(systemName: "calendar.badge.clock")
                    .rotation3DEffect(.degrees(show || reduced ? 0 : -82), axis: (1, 0, 0), anchor: .top)
            }
        }
        .font(.title2)
        .foregroundStyle(.accentText)
        .frame(width: 76, height: 76)
        .decorationSurface(in: .circle)
        .opacity(show ? 1 : 0)
        .task {
            withAnimation(reduced ? .easeIn(duration: 0.15) : .snappy(duration: 0.32)) { show = true }
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.18)) { show = false } }
        }
    }
}

struct CalendarDayFinish: View {
    @Environment(\.dayFinished) private var finished

    var body: some View {
        if finished {
            VStack(spacing: 16) {
                DaySun()
                Text("All done for today.").font(.title2.bold())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .listRowSeparator(.hidden)
        }
    }
}
