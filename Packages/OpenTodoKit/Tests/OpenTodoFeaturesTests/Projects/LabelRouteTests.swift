import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing

@Suite("Label route")
struct LabelRouteTests {
    @Test("A pushed label survives storing and restoring the navigation")
    func restores() {
        let label = LabelID("fixture-en-label-errands")
        var state = NavigationState(selection: .projects)
        state.setPath([.label(label), .task("fixture-en-buy-milk")], for: .projects)
        let restored = NavigationState.decoded(from: state.encoded())
        #expect(restored.path(for: .projects) == [.label(label), .task("fixture-en-buy-milk")])
        #expect(restored == state)
    }

    @Test("Quick Add from a label's screen adds to the Inbox")
    func quickAddContext() {
        let context = QuickAddContext(destination: .projects, path: [.label("fixture-en-label-errands")])
        #expect(context == .inbox)
    }
}
