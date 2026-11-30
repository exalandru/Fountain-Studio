import AppKit
import FountainCore
@testable import FountainEditor
import Testing

/// Print fix B: a space before `?` `!` `:` `;` `»` and after `«` is not a line-break opportunity, in the editor AND in the
/// paginator that prints. The displayed-breaks convergence and `paginatorWrapsLikeTheTypesetter` run on `french-script`
/// too (EditorBehaviourTests); these are the direct witnesses.
@MainActor @Suite struct FrenchTypographyTests {
    static let marks: Set<Character> = ["?", "!", ":", ";", "»"]

    /// Lines the editor displays for the paragraphs of `text`: the visible text of each laid-out line.
    func displayedLines(_ c: FountainEditorController) -> [Int: [String]] {
        c.computePlanNow()
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        let start = c.contentStorage.documentRange.location
        var out: [Int: [String]] = [:]
        c.layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            let off = c.contentStorage.offset(from: start, to: f.rangeInElement.location)
            let ns = c.text as NSString
            var lines: [String] = []
            for lf in f.textLineFragments {
                let r = NSRange(location: off + lf.characterRange.location, length: lf.characterRange.length)
                guard NSMaxRange(r) <= ns.length else { continue }
                lines.append(ns.substring(with: r).trimmingCharacters(in: .newlines))
            }
            out[c.lineIndex(containing: off)] = lines
            return true
        }
        return out
    }

    /// A displayed line that starts with one of the marks, or whose previous line ends with `«`.
    func violations(_ paragraphs: [Int: [String]]) -> [String] {
        var bad: [String] = []
        for lines in paragraphs.values where lines.count > 1 {
            for (i, line) in lines.enumerated() where i > 0 {
                let first = line.trimmingCharacters(in: .whitespaces).first
                if let first, Self.marks.contains(first) { bad.append("line starts with \(first): \(line)") }
                if lines[i - 1].trimmingCharacters(in: .whitespaces).hasSuffix("«") { bad.append("« ends a line: \(lines[i - 1])") }
            }
        }
        return bad
    }

    @Test func noDisplayedLineStartsWithFrenchPunctuationAndTheBytesAreUntouched() throws {
        let text = FrenchScript.text()
        let c = makeEditor(text) { $0.showNotes = false }
        let bad = violations(displayedLines(c))
        #expect(bad.isEmpty, "\(bad.prefix(5))")
        #expect(c.text == text, "I2: the storage holds exactly the file text")
        #expect(!c.text.contains("\u{A0}"), "no no-break space was written")
        #expect(c.textView.string == text)
    }

    /// Measured on this system: the typesetter ALONE already keeps the marks with the word before them (UAX #14 LB13 for
    /// `? ! : ;`, LB19 for `»`, LB15a for `«` + space), so the orphaned `?` of the report is the paginator's (fixed in Core).
    /// The display substitution (U+00A0 in the displayed paragraph) is defence for systems whose line breaker predates
    /// LB15a; this test says when it stops being redundant: it fails the day the typesetter breaks there.
    @Test func theTypesetterAloneKeepsTheMarksTogetherOnThisSystem() throws {
        FountainEditorController.displaysFrenchGlue = false
        defer { FountainEditorController.displaysFrenchGlue = true }
        let c = makeEditor(FrenchScript.text()) { $0.showNotes = false }
        let shown = displayedLines(c)
        #expect(shown.values.contains { $0.count > 1 }, "the fixture wraps")
        #expect(violations(shown).isEmpty, "\(violations(shown).prefix(3))")
    }

    /// The paginator wraps the same way: no wrapped line starts with a mark or ends with `«`.
    @Test func thePaginatorNeverOrphansAMark() throws {
        let sp = parseScreenplay(FrenchScript.text())
        var checked = 0
        for e in sp.elements {
            let lines = wrapElement(e, cellWidth: CellWidthProvider.shared.function)
            guard lines.count > 1 else { continue }
            checked += 1
            for (i, line) in lines.enumerated() where i > 0 {
                #expect(!Self.marks.contains(line.first ?? " "), "paginator line starts with a mark: \(line)")
                #expect(!lines[i - 1].hasSuffix("«"), "paginator line ends with «: \(lines[i - 1])")
            }
        }
        #expect(checked >= 10, "the fixture must wrap many elements")
    }

    /// The display and the paginator agree line by line on the French fixture (the element-by-element witness).
    @Test(arguments: [true, false]) func displayedLinesEqualTheirWrappedLines(substitution: Bool) throws {
        FountainEditorController.displaysFrenchGlue = substitution
        defer { FountainEditorController.displaysFrenchGlue = true }
        let text = FrenchScript.text()
        let c = makeEditor(text) { $0.showNotes = false }
        let shown = displayedLines(c)
        let sp = parseScreenplay(c.lex)
        var compared = 0
        var different: [String] = []
        for e in sp.elements where [.action, .dialogue].contains(e.kind) && e.lineCount == 1 {
            let counted = wrapElement(e, cellWidth: CellWidthProvider.shared.function)
            guard let paragraph = shown[e.line] else { continue }
            compared += 1
            let a = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }, b = counted.map { $0.trimmingCharacters(in: .whitespaces) }
            if a != b { different.append("\(e.text)\n   shown \(a)\n   paginator \(b)") }
        }
        for d in different.prefix(6) { print("FRENCHDIFF \(d)") }
        #expect(different.isEmpty, "\(different.count) of \(compared) elements wrap differently from TextKit")
        #expect(compared >= 20)
    }
}
