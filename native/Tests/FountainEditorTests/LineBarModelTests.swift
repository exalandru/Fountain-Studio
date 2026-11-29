import Foundation
import FountainCore
import FountainEditor
import Testing

/// The line bar rules (Final Draft conventions, owner decision 2026-11-29), table driven.
@Suite struct LineBarModelTests {
    private func caret(at fragment: String, in text: String, end: Bool = true) -> Int {
        let r = (text as NSString).range(of: fragment)
        return end ? r.location + r.length : r.location
    }

    private func apply(_ edit: LineBarEdit, to doc: LexDocument) -> LexDocument {
        doc.applying(edit.edit).document
    }

    // MARK: the pure tables

    @Test func tabTableIsFinalDraftsAndBackwardsIsItsReverse() {
        let table: [(BarElement, BarElement, BarElement)] = [  // element, ⇥, ⇧⇥
            (.scene, .action, .transition), (.action, .character, .scene), (.character, .transition, .action),
            (.dialogue, .parenthetical, .parenthetical), (.parenthetical, .dialogue, .dialogue),
            (.transition, .scene, .character),
        ]
        for (e, forward, backward) in table {
            #expect(LineBarModel.tabNext(e) == forward, "⇥ from \(e)")
            #expect(LineBarModel.tabPrevious(e) == backward, "⇧⇥ from \(e)")
        }
    }

    @Test func returnTableIsFinalDraftsWithItsSeparators() {
        let table: [(BarElement, BarElement, String)] = [  // element, next, separator
            (.scene, .action, "\n\n"), (.action, .action, "\n\n"), (.character, .dialogue, "\n"),
            (.parenthetical, .dialogue, "\n"), (.dialogue, .action, "\n\n"), (.transition, .scene, "\n\n"),
        ]
        for (e, next, separator) in table {
            #expect(LineBarModel.returnNext(e) == next, "↩ after \(e)")
            #expect(LineBarModel.returnSeparator(e) == separator, "↩ separator after \(e)")
        }
    }

    // MARK: edits on non-empty lines

    @Test func tabAndBackTabRetypeTheLineAndTheLexerReadsItBack() {
        // text, a fragment on the line, current element, ⇥ result, ⇧⇥ result
        let cases: [(String, String, BarElement, BarElement, BarElement)] = [
            ("INT. ROOM - DAY\n\nSome action.\n", "INT. ROOM - DAY", .scene, .action, .transition),
            ("Some words here.\n", "Some words here.", .action, .character, .scene),
            ("JULIE\nHello.\n", "JULIE", .character, .transition, .action),
            ("JULIE\nHello.\n", "Hello.", .dialogue, .parenthetical, .parenthetical),
            ("JULIE\n(softly)\nHello.\n", "(softly)", .parenthetical, .dialogue, .dialogue),
            ("Action.\n\nCUT TO:\n\nINT. X - DAY\n", "CUT TO:", .transition, .scene, .character),
        ]
        for (text, fragment, current, forward, backward) in cases {
            let doc = LexDocument(text: text)
            let c = caret(at: fragment, in: text)
            #expect(LineBarModel.currentElement(doc, caret: c) == current, "\(fragment) is \(current)")
            for (backwards, expected) in [(false, forward), (true, backward)] {
                let edit = LineBarModel.tabEdit(doc, caret: c, backwards: backwards)
                #expect(edit != nil, "\(fragment): \(backwards ? "⇧⇥" : "⇥") must edit")
                guard let edit else { continue }
                let after = apply(edit, to: doc)
                #expect(
                    LineBarModel.currentElement(after, caret: edit.caret) == expected,
                    "\(fragment): \(backwards ? "⇧⇥" : "⇥") expected \(expected), got \(String(describing: LineBarModel.currentElement(after, caret: edit.caret))) in \(after.text.debugDescription)")
            }
        }
    }

    @Test func dialogueNeedsACueAboveOtherwiseNothingChanges() {
        let doc = LexDocument(text: "Plain action.\n\n(a thing)\n")
        let c = caret(at: "(a thing)", in: doc.text)
        // A parenthetical outside dialogue is just action: it has no table row to follow.
        #expect(LineBarModel.currentElement(doc, caret: c) == .action)
    }

    @Test func returnAtTheEndOfALineOpensTheNextElement() {
        let cases: [(String, String, BarElement, String)] = [  // text, fragment, current, inserted
            ("INT. ROOM - DAY\n\nAction.\n", "INT. ROOM - DAY", .scene, "\n\n"),
            ("INT. ROOM - DAY\n\nAction.\n", "Action.", .action, "\n\n"),
            ("JULIE\nHello.\n", "JULIE", .character, "\n"),
            ("JULIE\n(softly)\nHello.\n", "(softly)", .parenthetical, "\n"),
            ("JULIE\nHello.\n", "Hello.", .dialogue, "\n\n"),
            ("Action.\n\nCUT TO:\n\nINT. X - DAY\n", "CUT TO:", .transition, "\n\n"),
        ]
        for (text, fragment, current, inserted) in cases {
            let doc = LexDocument(text: text)
            let c = caret(at: fragment, in: text)
            #expect(LineBarModel.currentElement(doc, caret: c) == current)
            let edit = LineBarModel.returnEdit(doc, caret: c)
            #expect(edit?.edit.replacement == inserted, "↩ after \(current)")
            #expect(edit?.edit.range == c..<c)
            #expect(edit?.caret == c + inserted.utf16.count)
        }
        // Mid-line and on an empty line the plain line break applies.
        let doc = LexDocument(text: "JULIE\nHello.\n\n")
        #expect(LineBarModel.returnEdit(doc, caret: 8) == nil)
        #expect(LineBarModel.returnEdit(doc, caret: 13) == nil)
    }

    // MARK: empty lines

    @Test func emptyLinesHaveTheElementTheirPositionImplies() {
        let cases: [(String, BarElement)] = [
            ("Action.\n\n", .action),  // after a blank line
            ("JULIE\n", .dialogue),  // under a cue
            ("JULIE\n(softly)\n", .dialogue),  // under a parenthetical
            ("Hello.\n\nCUT TO:\n\n", .scene),  // after a transition
            ("INT. ROOM - DAY\n\n", .action),  // after a scene heading
            ("", .action),
        ]
        for (text, expected) in cases {
            let doc = LexDocument(text: text)
            #expect(LineBarModel.currentElement(doc, caret: text.utf16.count) == expected, "\(text.debugDescription)")
        }
    }

    @Test func tabOnAnEmptyLineStartsTheNextElement() {
        // text, ⇥ inserts (nil = nothing), ⇧⇥ inserts, caret offset back from the end of the insert
        let cases: [(String, String?, String?)] = [
            ("Action.\n\n", "@", "INT. "),  // Action context: Character / back to Scene
            ("JULIE\n", "()", "()"),  // Dialogue context: Parenthetical
            ("JULIE\n(softly)\n", "()", "()"),
            ("Hello.\n\nCUT TO:\n\n", nil, ">"),  // Scene context: Action (already is: nothing) / Transition
        ]
        for (text, forward, backward) in cases {
            let doc = LexDocument(text: text)
            let c = text.utf16.count
            #expect(LineBarModel.tabEdit(doc, caret: c)?.edit.replacement == forward, "⇥ on \(text.debugDescription)")
            #expect(LineBarModel.tabEdit(doc, caret: c, backwards: true)?.edit.replacement == backward, "⇧⇥ on \(text.debugDescription)")
        }
        // The parenthetical lands with the caret between the parentheses.
        let doc = LexDocument(text: "JULIE\n")
        let edit = LineBarModel.tabEdit(doc, caret: 6)
        #expect(edit?.caret == 7)
    }

    // MARK: ↩ on a cue that nothing follows yet (anticipated Character)

    /// (text up to the caret, ↩ inserts, anticipated cue?, bar element of the new empty line)
    static let cueCases: [(String, String, Bool, BarElement)] = [
        ("Before.\n\nMARC", "\n", true, .dialogue),
        ("Before.\n\nMARC (V.O.)", "\n", true, .dialogue),
        ("Before.\n\nMARC (CONT'D)", "\n", true, .dialogue),
        ("Before.\n\nMARC ^", "\n", true, .dialogue),
        ("Before.\n\nINT. BAR", "\n\n", false, .action),
        ("Before.\n\nCUT TO:", "\n\n", false, .scene),
        ("Before.\n\n!LOUD", "\n\n", false, .action),
        ("Before.\n\nmarc", "\n\n", false, .action),
        ("Before.\nMARC", "\n\n", false, .action),
        ("Before.\n\n> MARC <", "\n\n", false, .action),
    ]

    @Test(arguments: cueCases.indices)
    func returnAfterATypedCueIsOneBreakAndTheBarShowsDialogue(_ index: Int) {
        let (text, separator, anticipated, nextElement) = Self.cueCases[index]
        let doc = LexDocument(text: text)
        let lineIndex = doc.lines.count - 1
        #expect(LineBarModel.anticipatesCharacter(doc, line: lineIndex) == anticipated, "\(text.debugDescription)")
        let edit = LineBarModel.returnEdit(doc, caret: text.utf16.count)
        #expect(edit?.edit.replacement == separator, "\(text.debugDescription): ↩ inserts \(separator.debugDescription)")
        guard let edit else { return }
        let after = doc.applying(edit.edit).document
        let caretElement = LineBarModel.currentElement(after, caret: edit.caret)
        #expect(caretElement == nextElement, "\(text.debugDescription): the bar on the new line")
    }

    @Test func aCueWithALineAfterItIsDecidedByTheLexerNotAnticipated() {
        let doc = LexDocument(text: "Before.\n\nMARC\nHello.")
        #expect(doc.lines[2].kind == .character)
        #expect(!LineBarModel.anticipatesCharacter(doc, line: 2))
        #expect(LineBarModel.returnEdit(doc, caret: 13)?.edit.replacement == "\n")
    }
}
