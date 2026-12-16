#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

extension EnvironmentValues {
    @Entry public var taskHapticsEnabled = true
    @Entry public var arrivingTask: TaskID?
    @Entry public var dayFinished = false
    @Entry public var animateDaySun = false
    @Entry public var inboxEmptied = false
}

/// The static checkmark and heading carry the same meaning without motion.
public struct DaySun: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.animateDaySun) private var animate
    @State private var opened = false
    public init() {}

    public var body: some View {
        ZStack {
            Circle().fill(.tint.opacity(0.1))
            if !reduced && animate {
                Circle().stroke(.tint, lineWidth: 2)
                    .scaleEffect(opened ? 1.32 : 0.6)
                    .opacity(opened ? 0 : 0.32)
                    .animation(.easeOut(duration: 0.68), value: opened)
            }
            ForEach(0..<12, id: \.self) { i in
                ZStack {
                    Capsule().frame(width: 3, height: 10).offset(y: -39)
                        .scaleEffect(opened || reduced || !animate ? 1 : 0.52)
                        .animation(reduced ? nil : .bouncy(duration: 0.42).delay(Double(i) * 0.012), value: opened)
                    if !reduced && animate {
                        Circle().frame(width: i.isMultiple(of: 2) ? 4 : 2)
                            .offset(y: opened ? -72 : -38)
                            .opacity(opened ? 0 : 1)
                            .animation(.easeOut(duration: 0.55).delay(0.1), value: opened)
                    }
                }
                .rotationEffect(.degrees(Double(i) * 30))
            }
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 50))
                .scaleEffect(opened || reduced || !animate ? 1 : 0.75)
                .animation(reduced ? nil : .bouncy(duration: 0.36), value: opened)
        }
        .foregroundStyle(.accentText)
        .frame(width: 112, height: 112)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { opened = true }
    }
}

struct TaskArrival: ViewModifier {
    let id: TaskID
    @Environment(\.arrivingTask) private var arriving
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var offset = 0.0

    func body(content: Content) -> some View {
        content
            .opacity(1 - offset * 0.65)
            .offset(y: reduced ? 0 : 9 * offset)
            .task(id: arriving == id) {
                guard arriving == id else {
                    offset = 0
                    return
                }
                offset = 1
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                withAnimation(.easeOut(duration: 0.23)) { offset = 0 }
            }
    }
}
#endif
