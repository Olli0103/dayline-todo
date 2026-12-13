import OpenTodoFeatures
import OpenTodoModel
import Testing

/// Quick Add's title editor (issue #191): focus is never asked for again once it was
/// seen or the user typed, and the text is replaced only when its characters or
/// highlights differ, keeping the insertion point.
struct QuickAddTitleFocusTests {
    private func retry(_ focus: inout QuickAddTitleFocus, isFocused: Bool, isShowingOtherUI: Bool) -> Bool {
        focus.shouldRetry(isFocused: isFocused, isShowingOtherUI: isShowingOtherUI)
    }

    @Test func retriesWhileNotFocusedAndUntouched() {
        var focus = QuickAddTitleFocus()
        #expect(retry(&focus, isFocused: false, isShowingOtherUI: false))
        #expect(retry(&focus, isFocused: false, isShowingOtherUI: false))
        #expect(!focus.isSettled)
    }

    @Test func stopsForGoodAfterFirstKeystroke() {
        // The Mac popover's text view never reports focus: after `R` the retries must
        // end, or the insertion point jumps to the start (`R`, `ep` → `epR`).
        var focus = QuickAddTitleFocus()
        #expect(retry(&focus, isFocused: false, isShowingOtherUI: false))
        focus.userTyped()
        for _ in 0..<QuickAddTitleFocus.retries {
            #expect(!retry(&focus, isFocused: false, isShowingOtherUI: false))
        }
        #expect(focus.isSettled)
    }

    @Test func stopsForGoodOnceFocusWasSeen() {
        var focus = QuickAddTitleFocus()
        #expect(!retry(&focus, isFocused: true, isShowingOtherUI: false))
        // Focus moved away later (a picker, a click elsewhere): not taken back.
        #expect(!retry(&focus, isFocused: false, isShowingOtherUI: false))

        var seen = QuickAddTitleFocus()
        seen.focusSeen()
        #expect(!retry(&seen, isFocused: false, isShowingOtherUI: false))
    }

    @Test func waitsWhileOtherUIHasFocus() {
        var focus = QuickAddTitleFocus()
        #expect(!retry(&focus, isFocused: false, isShowingOtherUI: true))
        #expect(!focus.isSettled, "A dialog only pauses the retries")
        #expect(retry(&focus, isFocused: false, isShowingOtherUI: false))
    }

    @Test func retryBudget() {
        #expect(QuickAddTitleFocus.retries == 6)
        #expect(QuickAddTitleFocus.retryInterval == .milliseconds(300))
    }
}

struct QuickAddEditorTextTests {
    private func token(_ range: Range<Int>, in line: String) -> QuickAddToken {
        QuickAddToken(value: .priority(1), range: range, in: line)!
    }

    @Test func sameCharactersWithoutHighlightsNeedNoUpdate() {
        // What the editor reports after a keystroke: same characters, other attributes.
        let wanted = QuickAddEditorText(line: "R", tokens: [])
        let shown = QuickAddEditorText(line: "R", highlights: [])
        #expect(!wanted.needsUpdate(from: shown))
    }

    @Test func differentCharactersNeedUpdate() {
        let wanted = QuickAddEditorText(line: "Buy milk", tokens: [])
        #expect(wanted.needsUpdate(from: QuickAddEditorText(line: "Buy milk\n", highlights: [])))
        #expect(wanted.needsUpdate(from: QuickAddEditorText(line: "", highlights: [])))
    }

    @Test func differentHighlightsNeedUpdate() {
        let line = "Call mum tomorrow"
        let wanted = QuickAddEditorText(line: line, tokens: [token(9..<17, in: line)])
        #expect(wanted.needsUpdate(from: QuickAddEditorText(line: line, highlights: [])))
        // A letter typed after the words took their colour.
        let extended = "Call mum tomorrowx"
        let wantedExtended = QuickAddEditorText(line: extended, tokens: [token(9..<17, in: extended)])
        #expect(wantedExtended.needsUpdate(from: QuickAddEditorText(line: extended, highlights: [9..<18])))
        #expect(!wanted.needsUpdate(from: QuickAddEditorText(line: line, highlights: [9..<17])))
    }

    @Test func highlightsAreNormalised() {
        let line = "p1 tomorrow"
        let text = QuickAddEditorText(line: line, highlights: [3..<11, 0..<2, 2..<3, 20..<25, -1..<1, 4..<4])
        // Touching ranges merge (one colour reads back as one run); outside or empty
        // ranges are dropped.
        #expect(text.highlights == [0..<11])
        #expect(
            !QuickAddEditorText(line: line, tokens: [token(0..<2, in: line), token(2..<11, in: line)])
                .needsUpdate(from: QuickAddEditorText(line: line, highlights: [0..<11])))
    }

    @Test func caretKeepsOffsetBeforeTheChange() {
        // Highlight only: nothing changed, the insertion point stays.
        #expect(QuickAddEditorText.caret(3, from: "Rep", to: "Rep") == 3)
        #expect(QuickAddEditorText.caret(1, from: "Rep", to: "Rep") == 1)
        // A pasted line break became a space: same length, same place.
        #expect(QuickAddEditorText.caret(4, from: "ab\ncd", to: "ab cd") == 4)
    }

    @Test func caretKeepsDistanceFromTheEndAfterTheChange() {
        // Return typed in the middle is taken out again: the insertion point stays
        // before "cd".
        #expect(QuickAddEditorText.caret(3, from: "ab\ncd", to: "abcd") == 2)
        // Return at the end.
        #expect(QuickAddEditorText.caret(5, from: "Rep\n", to: "Rep") == 3)
    }

    @Test func caretInsideTheChangeGoesToItsEnd() {
        #expect(QuickAddEditorText.caret(3, from: "abXYZcd", to: "ab-cd") == 3)
    }

    @Test func caretAfterWholeLineReplaced() {
        // A restored draft: the insertion point goes to the end.
        #expect(QuickAddEditorText.caret(0, from: "", to: "Buy milk") == 8)
        // Saved or discarded: the line is empty.
        #expect(QuickAddEditorText.caret(8, from: "Buy milk", to: "") == 0)
        // Out of range values are clamped.
        #expect(QuickAddEditorText.caret(99, from: "abc", to: "abc") == 3)
        #expect(QuickAddEditorText.caret(-4, from: "abc", to: "abc") == 0)
    }

    @Test func caretCountsCharacters() {
        #expect(QuickAddEditorText.caret(2, from: "👍🏽é\n", to: "👍🏽é") == 2)
    }
}
