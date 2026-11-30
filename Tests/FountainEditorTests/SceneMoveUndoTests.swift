import AppKit
import FountainCore
import Foundation
import Testing
@testable import FountainEditor

/// I4: a reorder on the Board / Timeline is a text edit on the document, ONE undo step through the
/// editor's undo manager. (No #expect on the controller object itself: only on strings and numbers.)
@MainActor @Suite struct SceneMoveUndoTests {
    static let doc = "# ACT ONE\n\nINT. A - DAY\n\n= Synopsis A.\n\nAction A.\n\nINT. B - DAY\n\nAction B.\n\n# ACT TWO\n\nEXT. C - NIGHT\n\nAction C.\n"

    func ids(_ text: String) -> [String] { parseScreenplay(text).scenes.map(\.id) }

    @Test func oneMoveChangesTheTextAndOneUndoRestoresItByteForByte() throws {
        let c = makeEditor(Self.doc)
        let id = ids(Self.doc)
        let caret = c.moveScene(id: id[0], relativeTo: id[2], after: true)
        #expect(caret != nil)
        let moved = c.text
        #expect(moved != Self.doc)
        #expect(parseScreenplay(moved).scenes.map(\.heading) == ["INT. B - DAY", "EXT. C - NIGHT", "INT. A - DAY"])
        #expect(moved.hasSuffix("INT. A - DAY\n\n= Synopsis A.\n\nAction A.\n"))
        #expect(c.textView.selectedRange().location == caret)
        #expect(c.undoManager.canUndo)
        c.undoManager.undo()
        #expect(c.text == Self.doc)
        #expect(!c.undoManager.canUndo)
        c.undoManager.redo()
        #expect(c.text == moved)
    }

    @Test func aDropAcrossActsIsAlsoOneStep() throws {
        let c = makeEditor(Self.doc)
        let id = ids(Self.doc)
        #expect(c.moveScene(id: id[1], relativeTo: id[2], after: false) != nil)
        #expect(c.text.contains("# ACT TWO\n\nINT. B - DAY\n\nAction B.\n\nEXT. C - NIGHT"))
        c.undoManager.undo()
        #expect(c.text == Self.doc)
        #expect(!c.undoManager.canUndo)
    }

    @Test func twoMovesAreTwoUndoSteps() throws {
        let c = makeEditor(Self.doc)
        let id = ids(Self.doc)
        c.moveScene(id: id[0], relativeTo: id[2], after: true)
        let afterFirst = c.text
        let now = ids(afterFirst)
        c.moveScene(id: now[2], relativeTo: now[0], after: false)
        #expect(c.text != afterFirst)
        c.undoManager.undo()
        #expect(c.text == afterFirst)
        c.undoManager.undo()
        #expect(c.text == Self.doc)
    }

    @Test func aStaleOrNoOpDropTouchesNothing() {
        let c = makeEditor(Self.doc)
        let id = ids(Self.doc)
        #expect(c.moveScene(id: id[0], relativeTo: id[0], after: true) == nil)
        #expect(c.moveScene(id: "gone", relativeTo: id[1], after: true) == nil)
        #expect(c.moveScene(id: id[0], relativeTo: "gone", after: false) == nil)
        #expect(c.text == Self.doc)
        #expect(!c.undoManager.canUndo)
    }

    @Test func crlfDocumentKeepsItsLineEndings() throws {
        let crlf = Self.doc.replacingOccurrences(of: "\n", with: "\r\n")
        let c = makeEditor(crlf)
        let id = ids(crlf)
        #expect(c.moveScene(id: id[0], relativeTo: id[2], after: true) != nil)
        var previous: UInt8 = 0
        var bare = 0
        for byte in c.text.utf8 {
            if byte == 0x0A && previous != 0x0D { bare += 1 }
            previous = byte
        }
        #expect(bare == 0)
        c.undoManager.undo()
        #expect(c.text == crlf)
    }
}
