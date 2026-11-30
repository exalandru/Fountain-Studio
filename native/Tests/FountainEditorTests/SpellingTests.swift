import AppKit
import FountainCore
@testable import FountainEditor
import Testing

// Step 10: what the spell checker may flag. Prose is checked; sluglines, cues, transitions and the names of the
// script are not. (The checker's own verdict is NSSpellChecker's: these tests ask the filter, not the dictionary.)

@MainActor @Suite struct SpellingFilterTests {
    private static let script = "INT. CAFÉ DES AMIS - JOUR\n\nJulie regarde Marcelle.\n\nMARCELLE\nBonjour.\n\nCUT TO:\n\nJulie sourit au café.\n"

    private func range(of word: String, in c: FountainEditorController, nth: Int = 1) -> NSRange {
        var from = 0, found = 0
        let ns = c.text as NSString
        while true {
            let r = ns.range(of: word, options: [], range: NSRange(location: from, length: ns.length - from))
            precondition(r.location != NSNotFound)
            found += 1
            if found == nth { return r }
            from = r.upperBound
        }
    }

    @Test func slugCuesAndTransitionsAreNotChecked() {
        let c = makeEditor(Self.script)
        #expect(c.isSpellingException(range(of: "CAFÉ", in: c)))  // slugline
        #expect(c.isSpellingException(range(of: "MARCELLE", in: c, nth: 1)))  // the cue
        #expect(c.isSpellingException(range(of: "CUT", in: c)))  // transition
    }

    @Test func proseIsChecked() {
        let c = makeEditor(Self.script)
        #expect(!c.isSpellingException(range(of: "regarde", in: c)))
        #expect(!c.isSpellingException(range(of: "sourit", in: c)))
    }

    @Test func namesOfTheScriptAreNotMistakesInProse() {
        let c = makeEditor(Self.script)
        #expect(c.isSpellingException(range(of: "Marcelle", in: c)))  // action text, a name from a cue
        #expect(c.isSpellingException(range(of: "café", in: c)))  // action text, a word of a slugline
    }

    @Test func theDelegateDropsTheDotOfAnException() {
        let c = makeEditor(Self.script)
        let flag = 1  // NSSpellingStateSpellingFlag
        #expect(c.textView(c.textView, shouldSetSpellingState: flag, range: range(of: "Marcelle", in: c)) == 0)
        #expect(c.textView(c.textView, shouldSetSpellingState: flag, range: range(of: "regarde", in: c)) == flag)
    }

    @Test func editingRefreshesTheNames() {
        let c = makeEditor(Self.script)
        #expect(!c.isSpellingException(range(of: "Julie", in: c)))
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        c.undoManager.beginUndoGrouping()
        defer { c.undoManager.endUndoGrouping() }
        c.textView.insertText("\nJULIE\nOui.\n", replacementRange: c.textView.selectedRange())
        #expect(c.isSpellingException(range(of: "Julie", in: c)))
    }
}
