import AppKit
import FountainCore
import Foundation
import Testing
@testable import FountainEditor

/// B / I / U (the Electron `formatSelection`): table-driven on the pure function, then through the editor.
@MainActor @Suite struct InlineFormatTests {
    struct Case: CustomStringConvertible, Sendable {
        var name: String, text: String, select: String, mark: InlineMark, result: String, selected: String
        var description: String { name }
    }

    nonisolated static let table: [Case] = [
        Case(name: "wrap bold", text: "a word here", select: "word", mark: .bold, result: "a **word** here", selected: "word"),
        Case(name: "wrap italic", text: "a word here", select: "word", mark: .italic, result: "a *word* here", selected: "word"),
        Case(name: "wrap underline", text: "a word here", select: "word", mark: .underline, result: "a _word_ here", selected: "word"),
        Case(name: "remove bold", text: "a **word** here", select: "word", mark: .bold, result: "a word here", selected: "word"),
        Case(name: "remove italic", text: "a *word* here", select: "word", mark: .italic, result: "a word here", selected: "word"),
        Case(name: "remove underline", text: "a _word_ here", select: "word", mark: .underline, result: "a word here", selected: "word"),
        // Nested: bold-italic is `***x***`.
        Case(name: "italic on bold wraps again", text: "a **word** here", select: "word", mark: .italic, result: "a ***word*** here", selected: "word"),
        Case(name: "bold on italic wraps again", text: "a *word* here", select: "word", mark: .bold, result: "a ***word*** here", selected: "word"),
        Case(name: "remove bold from bold-italic", text: "a ***word*** here", select: "word", mark: .bold, result: "a *word* here", selected: "word"),
        Case(name: "remove italic from bold-italic", text: "a ***word*** here", select: "word", mark: .italic, result: "a **word** here", selected: "word"),
        Case(name: "underline inside bold", text: "a **word** here", select: "word", mark: .underline, result: "a **_word_** here", selected: "word"),
        Case(name: "remove underline inside bold", text: "a **_word_** here", select: "word", mark: .underline, result: "a **word** here", selected: "word"),
        Case(name: "marks on one side only wrap", text: "a **word here", select: "word", mark: .bold, result: "a ****word** here", selected: "word"),
        // The marks are hidden in the editor: a selection that takes them in (whole or partly) toggles the text's
        // mark, never wraps the marks again (the owner's report: `***x***` became `*****x*****`).
        Case(name: "selection over the marks removes bold", text: "a **b** c", select: "**b**", mark: .bold, result: "a b c", selected: "b"),
        Case(name: "selection over part of the marks", text: "a ***word*** here", select: "**word**", mark: .bold, result: "a *word* here", selected: "word"),
        Case(name: "selection ending inside the marks", text: "a ***word*** here", select: "word**", mark: .italic, result: "a **word** here", selected: "word"),
        Case(name: "italic over a selected bold word", text: "a **word** here", select: "**word**", mark: .italic, result: "a ***word*** here", selected: "word"),
        Case(name: "spaces at the edges are left out", text: "a word here", select: " word ", mark: .bold, result: "a **word** here", selected: "word"),
        Case(name: "bold on underline adds outside the text", text: "a _word_ here", select: "_word_", mark: .bold, result: "a _**word**_ here", selected: "word"),
        Case(name: "bold found beyond the underscore", text: "a ***_word_*** here", select: "word", mark: .bold, result: "a *_word_* here", selected: "word"),
        Case(name: "underline removed inside bold-italic", text: "a ***_word_*** here", select: "_word_", mark: .underline, result: "a ***word*** here", selected: "word"),
        Case(name: "each line gets its own marks", text: "one two\nthree\n", select: "one two\nthree", mark: .bold, result: "**one two**\n**three**\n", selected: "one two**\n**three"),
        Case(name: "lines all bold are unbolded", text: "**one**\n**two**\n", select: "one**\n**two", mark: .bold, result: "one\ntwo\n", selected: "one\ntwo"),
        Case(name: "lines partly bold are all bolded", text: "**one**\ntwo\n", select: "one**\ntwo", mark: .bold, result: "**one**\n**two**\n", selected: "one**\n**two"),
        Case(name: "accents and astral characters keep UTF-16 ranges", text: "é 😀 mot", select: "😀 mot", mark: .italic, result: "é *😀 mot*", selected: "😀 mot"),
        Case(name: "whole line", text: "word", select: "word", mark: .bold, result: "**word**", selected: "word"),
    ]

    @Test(arguments: table)
    func pureEdit(_ c: Case) throws {
        let ns = c.text as NSString
        let range = ns.range(of: c.select)
        let edit = try #require(InlineFormatter.edit(c.mark, in: c.text, selection: range))
        var out = ns
        for change in edit.changes.reversed() { out = out.replacingCharacters(in: change.range, with: change.replacement) as NSString }
        #expect(out as String == c.result)
        // Changes are ascending and disjoint (a batch applied in original coordinates).
        for (a, b) in zip(edit.changes, edit.changes.dropFirst()) { #expect(NSMaxRange(a.range) <= b.range.location) }
        // The selection is on the inner text of the result.
        #expect((out as String as NSString).substring(with: shiftedSelection(edit, in: c.text, result: out as String)) == c.selected)
    }

    /// `edit.selection` is in NEW coordinates already.
    func shiftedSelection(_ edit: FormatEdit, in text: String, result: String) -> NSRange { edit.selection }

    @Test func emptySelectionIsANoOp() {
        for mark in InlineMark.allCases {
            #expect(InlineFormatter.edit(mark, in: "abc", selection: NSRange(location: 1, length: 0)) == nil)
            // Only marks and spaces selected: nothing to format.
            #expect(InlineFormatter.edit(mark, in: "a ** b", selection: NSRange(location: 1, length: 4)) == nil)
        }
        let c = makeEditor("abc def\n")
        c.setSelection(NSRange(location: 2, length: 0))
        #expect(c.applyFormat(.bold) == .emptySelection)
        #expect(c.text == "abc def\n")
        #expect(!c.undoManager.canUndo)
    }

    @Test func throughTheEditorOneUndoStepAndTheSelectionStays() {
        let original = "Un mot ici.\n"
        let c = makeEditor(original)
        let word = (original as NSString).range(of: "mot")
        c.setSelection(word)
        #expect(c.applyFormat(.bold) == .applied)
        #expect(c.text == "Un **mot** ici.\n")
        #expect((c.text as NSString).substring(with: c.textView.selectedRange()) == "mot")
        // Again: removes, still ONE step each.
        #expect(c.applyFormat(.bold) == .applied)
        #expect(c.text == original)
        c.undoManager.undo()
        #expect(c.text == "Un **mot** ici.\n")
        c.undoManager.undo()
        #expect(c.text == original)
        #expect(!c.undoManager.canUndo)
    }

    @Test func removalIsOneUndoStepToo() {
        let c = makeEditor("a **mot** b\n")
        c.setSelection(NSRange(location: 4, length: 3))
        c.applyFormat(.bold)
        #expect(c.text == "a mot b\n")
        c.undoManager.undo()
        #expect(c.text == "a **mot** b\n")
    }

    @Test func litStateComesFromCoreInlineSpans() {
        let c = makeEditor("Un **gras** et *italique* et _souligné_ et ***les deux***.\n")
        func active(_ s: String) -> Set<InlineMark> {
            let r = (c.text as NSString).range(of: s)
            c.setSelection(r)
            return c.activeMarks
        }
        #expect(active("gras") == [.bold])
        #expect(active("italique") == [.italic])
        #expect(active("souligné") == [.underline])
        #expect(active("les deux") == [.bold, .italic])
        #expect(active("Un ") == [])
        // A caret inside a span lights it.
        c.setSelection(NSRange(location: (c.text as NSString).range(of: "gras").location + 2, length: 0))
        #expect(c.activeMarks == [.bold])
        // A selection that leaves the span does not.
        let r = (c.text as NSString).range(of: "gras et")
        c.setSelection(r)
        #expect(c.activeMarks == [])
    }
}
