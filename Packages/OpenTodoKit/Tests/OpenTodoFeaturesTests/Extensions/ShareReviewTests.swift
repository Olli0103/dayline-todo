import Foundation
import OpenTodoExtensionBridge
import OpenTodoFeatures
import Testing

@MainActor
@Suite("Review an earlier shared task")
struct ShareReviewTests {
    @Test("An intake refresh keeps edits across windows and signing out clears them")
    func refresh() throws {
        let review = ShareReview()
        let original = ExtensionCommand(
            accountID: "A", action: .create(taskID: "t", title: "Title", notes: "Original"),
            issuedAt: Date(timeIntervalSince1970: 0), source: .share)
        review.show(original)
        let first = try #require(review.editor)
        first.notes = "Edited"
        review.show(original)
        #expect(review.editor === first)
        #expect(review.editor?.notes == "Edited")
        review.show(nil)
        #expect(review.editor == nil)
        var next = original
        next.accountID = "B"
        next.action = .create(taskID: "t", title: "Different", notes: nil)
        review.show(next)
        first.failed = true
        #expect(review.editor?.command == next)
        #expect(review.editor?.notes == "")
        #expect(review.editor?.failed == false)
        #expect(review.editor?.title == "Different")
    }
}
