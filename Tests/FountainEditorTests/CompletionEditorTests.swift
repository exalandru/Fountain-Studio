import AppKit
import FountainCore
@testable import FountainEditor
import Testing

// Step 3c, the editing side: when the popup opens, what the keys do (precedence over the Final Draft
// ↩ / ⇥ cycling and the anticipated-cue ↩), accepting as one undo step, closing. The rules and the
// ordering themselves are Core's (CompletionTests in FountainCoreTests).

@MainActor
private func completionEditor(_ text: String, atEnd: Bool = true) -> FountainEditorController {
    let c = makeEditor(text)
    c.computePlanNow()  // the index of the parse reaches the editor with the plan
    if atEnd { c.setSelection(NSRange(location: c.text.utf16.count, length: 0)) }
    return c
}

/// A key as the window delivers it: inside the undo group the event loop opens (the tests turn that off).
@MainActor
private func press(_ c: FountainEditorController, _ key: () -> Void) {
    c.undoManager.beginUndoGrouping()
    key()
    c.undoManager.endUndoGrouping()
}

private let script = "Title: Test\n\nINT. RUE - NUIT\n\nJULIE\nBonjour.\n\nMARC\nSalut.\n\nJULIE\nOui.\n\nEXT. TOIT - JOUR\n\n"

@MainActor @Suite struct CompletionOpeningTests {
    @Test func theIndexComesWithThePlan() {
        let c = makeEditor(script)
        #expect(c.completionIndex.characters.isEmpty)  // not before a plan is applied (as the parse worker's answer)
        c.computePlanNow()
        #expect(c.completionIndex.characters == ["JULIE", "MARC"])
        #expect(c.completionIndex.locations == ["RUE", "TOIT"])
        #expect(Set(c.completionIndex.times) == ["NUIT", "JOUR"])
    }

    @Test func typingACuePrefixOpensTheListOfTheBlockStart() {
        let c = completionEditor(script)
        c.type("J")
        #expect(c.isCompletionVisible)
        #expect(c.completionRows.first?.text == "JULIE")
        #expect(c.completionRows.first?.tag == .character)
        #expect(c.completionRows.first?.matched == 1)
        #expect(c.completionFrom == script.utf16.count)
        c.type("U")
        #expect(c.completionRows.map(\.text) == ["JULIE"])
        #expect(c.completionRows.first?.matched == 2)
    }

    @Test func nothingTypedYetOpensNothing() {
        let c = completionEditor(script)
        #expect(!c.isCompletionVisible)  // arriving on the line is not typing
        c.setSelection(NSRange(location: 3, length: 0))
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        #expect(!c.isCompletionVisible)
    }

    @Test func theFirstCharacterOfABlockShowsEveryKindWithItsTag() {
        let c = completionEditor(script)
        c.type("I")
        let tags = Set(c.completionRows.map(\.tag))
        #expect(tags.contains(.scene))  // INT., INT./EXT., I/E.
        #expect(c.completionRows.first?.text == "INT.")
    }

    @Test func aTitlePageKeyAtTheTopOfTheFile() {
        let c = completionEditor("", atEnd: true)
        c.type("Au")
        #expect(c.completionRows.map(\.text) == ["Author: ", "Authors: "])
        #expect(c.completionRows.allSatisfy { $0.tag == .titleKey })
        press(c) { c.textView.insertNewline(nil) }
        #expect(c.text == "Author: ")
    }

    @Test func aTimeOfDayAfterTheDashOfAHeading() {
        let c = completionEditor(script)
        c.type("INT. RUE - N")
        #expect(c.isCompletionVisible)
        #expect(c.completionRows.first?.text == "NUIT")
        #expect(c.completionRows.first?.tag == .time)
        #expect(c.completionFrom == script.utf16.count + "INT. RUE - ".utf16.count)
    }

    @Test func aLocationAfterAScenePrefix() {
        let c = completionEditor(script)
        c.type("EXT. T")
        #expect(c.completionRows.first?.text == "TOIT")
        #expect(c.completionRows.first?.tag == .location)
    }

    @Test func aForcedCharacterAfterAt() {
        let c = completionEditor(script)
        c.type("@ma")
        #expect(c.completionRows.first?.text == "MARC")
    }

    @Test func plainActionTypingNeverOpensAnythingAndReturnIsWhatItWas() {
        let c = completionEditor(script)
        c.type("the door opens slowly")
        #expect(!c.isCompletionVisible)
        press(c) { c.textView.insertNewline(nil) }
        // Same keys on an editor with the completion switched off: the same text (the Final Draft rule).
        let control = makeEditor(script) { $0.autocomplete = false }
        control.computePlanNow()
        control.setSelection(NSRange(location: control.text.utf16.count, length: 0))
        control.type("the door opens slowly")
        press(control) { control.textView.insertNewline(nil) }
        #expect(c.text == control.text)
        #expect(c.text.hasPrefix(script + "the door opens slowly\n"))
    }

    @Test func autocompleteOffMeansNoPopup() {
        let c = makeEditor(script) { $0.autocomplete = false }
        c.computePlanNow()
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        c.type("JU")
        #expect(!c.isCompletionVisible)
    }

    @Test func aFullyTypedNameLeavesNothingToCompleteSoReturnIsNotHeld() {
        let c = completionEditor(script)
        c.type("JULIE")
        #expect(!c.isCompletionVisible)  // the best option is what is typed
        let before = c.text
        press(c) { c.textView.insertNewline(nil) }  // the anticipated-cue ↩ (below)
        #expect(c.text == before + "\n")
    }
}

@MainActor @Suite struct CompletionKeysTests {
    @Test func returnAcceptsTheSelectionAndInsertsNoLineBreak() {
        let c = completionEditor(script)
        c.type("JU")
        press(c) { c.textView.insertNewline(nil) }
        #expect(c.text == script + "JULIE")
        #expect(!c.isCompletionVisible)
        #expect(c.textView.selectedRange() == NSRange(location: c.text.utf16.count, length: 0))
    }

    @Test func tabAcceptsAndDoesNotCycleTheElement() {
        let c = completionEditor(script)
        c.type("MA")
        press(c) { c.textView.insertTab(nil) }
        #expect(c.text == script + "MARC")
        #expect(!c.text.contains("\t"))
    }

    @Test func withNoPopupReturnIsTheAnticipatedCueRuleAsBefore() {
        // After accepting there is no popup: ↩ is the Final Draft rule again (one break; the cue is drawn as a Character).
        let c = completionEditor(script)
        c.type("MA")
        press(c) { c.textView.insertNewline(nil) }  // accepts MARC
        #expect(c.text == script + "MARC")
        press(c) { c.textView.insertNewline(nil) }  // no popup: openNextElement
        #expect(c.text == script + "MARC\n")
        #expect(c.anticipatedCueLine != nil)
    }

    @Test func withNoPopupTabStillCyclesTheElement() {
        let c = completionEditor("Before.\n\nHello there.")
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        let before = c.text
        press(c) { c.textView.insertTab(nil) }
        #expect(c.text != before)  // the line was rewritten as the next element, not a tab character
        #expect(!c.text.contains("\t"))
    }

    @Test func shiftTabClosesThePopupThenCyclesBack() {
        let c = completionEditor(script)
        c.type("MA")
        #expect(c.isCompletionVisible)
        press(c) { c.textView.insertBacktab(nil) }
        #expect(!c.isCompletionVisible)
    }

    @Test func escapeClosesWithoutEditing() {
        let c = completionEditor(script)
        c.type("MA")
        press(c) { c.textView.cancelOperation(nil) }
        #expect(!c.isCompletionVisible)
        #expect(c.text == script + "MA")
    }

    @Test func arrowsMoveTheSelectionAndWrap() {
        let c = completionEditor(script)
        c.type("J")  // JULIE, then the options that contain a J? only JULIE and none: use the block start list with an empty prefix
        press(c) { c.textView.moveDown(nil) }
        #expect(c.completionSelectedIndex == 0)  // one row: wraps to itself
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        // A longer list: nothing typed but forced start of a block.
        let d = completionEditor(script)
        d.type("E")
        #expect(d.completionRows.count > 1)
        press(d) { d.textView.moveDown(nil) }
        #expect(d.completionSelectedIndex == 1)
        press(d) { d.textView.moveUp(nil) }
        press(d) { d.textView.moveUp(nil) }
        #expect(d.completionSelectedIndex == d.completionRows.count - 1)  // wrapped to the last
        press(d) { d.textView.moveDown(nil) }
        #expect(d.completionSelectedIndex == 0)
    }

    @Test func movingThenReturnAcceptsTheChosenRow() {
        let c = completionEditor(script)
        c.type("E")
        let second = c.completionRows[1].text
        press(c) { c.textView.moveDown(nil) }
        press(c) { c.textView.insertNewline(nil) }
        #expect(c.text == script + second)
    }

    @Test func arrowsAreTheNormalCaretMovesWithNoPopup() {
        let c = completionEditor("one\ntwo\nthree")
        c.setSelection(NSRange(location: 1, length: 0))
        press(c) { c.textView.moveDown(nil) }
        #expect(c.textView.selectedRange().location > 1)
        #expect(!c.isCompletionVisible)
    }

    @Test func typingNarrowsThePopupAndAnInvalidCharacterClosesIt() {
        let c = completionEditor(script)
        c.type("I")
        #expect(c.completionRows.map(\.text) == ["INT.", "INT./EXT.", "I/E."])
        c.type("N")
        #expect(c.completionRows.map(\.text) == ["INT.", "INT./EXT."])
        // "In": lower case is no longer a block start: asked again, nothing is offered, the popup is gone.
        c.type("n")
        #expect(!c.isCompletionVisible)
        let d = completionEditor(script)
        d.type("M")
        #expect(d.isCompletionVisible)
        d.type("a")
        #expect(!d.isCompletionVisible)
    }

    @Test func backspaceKeepsAnOpenPopupAndNeverOpensOne() {
        let c = completionEditor(script)
        c.type("MA")
        press(c) { c.textView.deleteBackward(nil) }
        #expect(c.isCompletionVisible)
        #expect(c.completionRows.first?.matched == 1)
        // A plain line: deleting opens nothing.
        let d = completionEditor("Before.\n\nJULIE\nHello")
        press(d) { d.textView.deleteBackward(nil) }
        #expect(!d.isCompletionVisible)
    }

    @Test func movingTheCaretClosesIt() {
        let c = completionEditor(script)
        c.type("MA")
        c.setSelection(NSRange(location: 0, length: 0))
        #expect(!c.isCompletionVisible)
    }

    @Test func undoAndPasteCloseItAndDoNotOpenOne() {
        let c = completionEditor(script)
        c.type("MA")
        c.undoManager.undo()
        #expect(!c.isCompletionVisible)
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        c.type("MA")
        #expect(c.isCompletionVisible)
        c.completionAroundPaste { c.textView.insertText("R", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(!c.isCompletionVisible)
    }

    @Test func aClickAcceptsTheRowClicked() {
        let c = completionEditor(script)
        c.type("I")
        let target = c.completionRows[2].text
        #expect(c.acceptCompletion(at: 2))
        #expect(c.text == script + target)
    }

    @Test func acceptingIsExactlyOneUndoStep() {
        let c = completionEditor(script)
        c.type("MA")
        let typed = c.text
        press(c) { c.textView.insertNewline(nil) }
        #expect(c.text == script + "MARC")
        c.undoManager.undo()
        #expect(c.text == typed)  // back to what was typed, in one step
        #expect(c.undoManager.canRedo)
        c.undoManager.redo()
        #expect(c.text == script + "MARC")
    }

    @Test func acceptingTouchesNothingButTheReplacedText() {
        // I2: the file is the text view's text; only [from, caret) changed.
        let c = completionEditor(script)
        c.type("INT. RUE - N")
        let before = c.text
        press(c) { c.textView.insertTab(nil) }
        let from = c.text.startIndex
        #expect(before.hasPrefix(script + "INT. RUE - "))
        #expect(c.text == script + "INT. RUE - NUIT")
        _ = from
    }

    @Test func aCaretInTheMiddleOfAWordReplacesOnlyWhatPrecedesIt() {
        let c = completionEditor(script)
        c.type("MAR")
        c.setSelection(NSRange(location: c.text.utf16.count - 1, length: 0))  // between A and R
        c.type("A")  // typing again re-evaluates at the caret ("MAA" + "R")
        // The text before the caret is "MAA": no character matches; nothing is offered.
        #expect(!c.isCompletionVisible)
    }
}

/// With a real window: the panel is a child window under the typed text, never key.
@MainActor @Suite struct CompletionPanelTests {
    @Test func theNonKeyPanelAppearsUnderTheCaretAndGoesAway() async throws {
        let c = completionEditor(script)
        c.planDelay = .milliseconds(10)
        let window = EditorWindow.make(controller: c, size: NSSize(width: 1100, height: 900), title: "completion")
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        await c.waitForPlan()
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        c.type("E")
        #expect(c.isCompletionVisible)
        // The window follows the key on the next turn of the run loop (never part of the keystroke).
        #expect(window.childWindows?.isEmpty ?? true)
        try await Task.sleep(for: .milliseconds(100))
        let panel = try #require(window.childWindows?.first as? CompletionPanel)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.isVisible)
        // Rows are 28 pt, at most 8 shown, 4 pt of padding above and below.
        let shown = min(c.completionRows.count, FountainEditorController.completionMaxRows)
        #expect(panel.frame.height == CGFloat(shown) * 28 + 8)
        // Under the line the text is typed on (screen coordinates grow upwards).
        var actual = NSRange()
        let anchor = c.textView.firstRect(forCharacterRange: NSRange(location: c.completionFrom ?? 0, length: 0), actualRange: &actual)
        #expect(panel.frame.maxY <= anchor.minY + 0.5 || panel.frame.minY >= anchor.maxY - 0.5)
        #expect(window.firstResponder === c.textView)  // the text view kept the keyboard
        press(c) { c.textView.cancelOperation(nil) }
        #expect(!c.isCompletionVisible)
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.childWindows?.isEmpty ?? true)
    }

    @Test func moreThanEightRowsScrollAndTheSelectionStaysInView() {
        let list = CompletionListView()
        let rows = (0..<20).map { CompletionRow(text: "NAME\($0)", tag: .character, matched: 0) }
        list.configure(rows: rows, selected: 0, top: 0, maxRows: 8) { $0.englishLabel }
        #expect(list.visibleRows == 8)
        #expect(list.fittingSize.height == CGFloat(8 * 28 + 8))
        list.configure(rows: Array(rows.prefix(3)), selected: 0, top: 0, maxRows: 8) { $0.englishLabel }
        #expect(list.visibleRows == 3)
    }

    @Test func theSelectionScrollsTheWindowOfRows() {
        // 12 rows in the model: moving down past the 8th shows the 9th.
        let names = (0..<12).map { "ZZ\(String(format: "%02d", $0))" }
        let text = names.map { "\($0)\nx\n" }.joined(separator: "\n") + "\n"
        let c = completionEditor(text)
        c.type("Z")
        #expect(c.completionRows.count >= 12)
        for _ in 0..<9 { press(c) { c.textView.moveDown(nil) } }
        #expect(c.completionSelectedIndex == 9)
        #expect(c.completion.top == 2)  // rows 2...9 are shown
        press(c) { c.textView.pageUp(nil) }
        #expect(c.completionSelectedIndex == 1)
        #expect(c.completion.top <= 1)
    }
}
