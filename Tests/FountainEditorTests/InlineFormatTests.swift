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
        // Owner's report (triple-click a line, then B): a line that already holds the mark in the middle was wrapped
        // again around it (`**Un **ciel** x**`), which no parser reads as bold and which shows its stars.
        Case(name: "bold over a line holding bold", text: "Un **ciel** immense, fin.", select: "Un **ciel** immense, fin.", mark: .bold, result: "**Un ciel immense, fin.**", selected: "Un ciel immense, fin."),
        Case(name: "bold over a word span holding bold", text: "a **b** c d", select: "a **b** c", mark: .bold, result: "**a b c** d", selected: "a b c"),
        Case(name: "italic over a line holding italic", text: "a *b* c", select: "a *b* c", mark: .italic, result: "*a b c*", selected: "a b c"),
        Case(name: "underline over a line holding underline", text: "a _b_ c", select: "a _b_ c", mark: .underline, result: "_a b c_", selected: "a b c"),
        Case(name: "bold over a line holding bold-italic keeps the italic", text: "a ***b*** c", select: "a ***b*** c", mark: .bold, result: "**a *b* c**", selected: "a *b* c"),
        Case(name: "italic over a line holding bold keeps the bold", text: "a **b** c", select: "a **b** c", mark: .italic, result: "*a **b** c*", selected: "a **b** c"),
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

    /// Clicking B / I / U again on the same selection never stacks marks, whatever the line already holds, and the
    /// marks that are left are all hidden in the formatted display (a leftover star shows as a visible `*`).
    @Test func repeatedToggleNeverStacksAndAllMarksStayHidden() {
        let original = "Un **ciel** immense, *cuivré*, _fin_ et ***rare***.\n"
        for mark in InlineMark.allCases {
            let c = makeEditor(original) { $0.formatted = true }
            c.setSelection(NSRange(location: 0, length: (original as NSString).length - 1))
            for _ in 0..<4 {
                #expect(c.applyFormat(mark) == .applied)
                let ns = c.text as NSString
                #expect(!c.text.contains("****"), "stacked marks after \(mark): \(c.text)")
                for line in c.lex.lines where line.kind != .empty {
                    var i = line.from
                    while i < line.to {
                        defer { i += 1 }
                        guard ns.character(at: i) == 0x2A || ns.character(at: i) == 0x5F else { continue }
                        let colour = c.textStorage.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor
                        #expect((colour?.alphaComponent ?? 1) < 0.01, "visible mark at \(i) after \(mark): \(c.text)")
                    }
                }
            }
        }
    }
}

/// Toggling Formatted mode hides or shows the marks, which changes how lines wrap: the document must be laid out again,
/// not keep the frames of the other mode (the owner's script drew lines over each other after Raw -> Formatted).
@MainActor @Suite struct FormattedToggleLayoutTests {
    @Test(arguments: [true, false])
    func togglingFormattedModeLaysTheDocumentOutAgain(_ startFormatted: Bool) async {
        var text = ""
        for i in 0..<40 {
            text += "INT. ROOM \(i) - DAY\n\n"
            text += String(repeating: "A **bold** word and *some italic* text, then _under_ and ***both*** words to fill the line out. ", count: 5) + "\n\n"
        }
        let c = makeEditor(text) { $0.formatted = startFormatted }
        c.computePlanNow()
        await c.layOutWholeDocument()
        c.options.formatted = !startFormatted
        await c.layOutWholeDocument()
        let fresh = makeEditor(text) { $0.formatted = !startFormatted }
        fresh.computePlanNow()
        fresh.layoutManager.ensureLayout(for: fresh.contentStorage.documentRange)
        func frames(_ e: FountainEditorController, ensure: Bool) -> [Int: CGFloat] {
            var out: [Int: CGFloat] = [:]
            let start = e.contentStorage.documentRange.location
            e.layoutManager.enumerateTextLayoutFragments(from: start, options: ensure ? [.ensuresLayout] : []) { f in
                out[e.contentStorage.offset(from: start, to: f.rangeInElement.location)] = f.layoutFragmentFrame.minY
                return true
            }
            return out
        }
        let shown = frames(c, ensure: false), expected = frames(fresh, ensure: true)
        let wrong = expected.filter { abs((shown[$0.key] ?? -1) - $0.value) > 0.5 }.count
        #expect(wrong == 0, "\(wrong) of \(expected.count) fragments are not where a fresh layout puts them after the toggle")
    }
}

@Suite struct ZoomStepsTests {
    @Test func stepsAreSteppedAndClamped() {
        #expect(ZoomSteps.steps == [0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0])
        #expect(ZoomSteps.larger(than: 1) == 1.1 && ZoomSteps.smaller(than: 1) == 0.9)
        #expect(ZoomSteps.larger(than: 2) == 2 && ZoomSteps.smaller(than: 0.75) == 0.75)
        #expect(ZoomSteps.nearest(1.37) == 1.25 && ZoomSteps.nearest(.nan) == 1 && ZoomSteps.nearest(40) == 2)
        #expect(ZoomSteps.label(1.25) == "125 %")
    }
}
