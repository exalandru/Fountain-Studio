import AppKit
import FountainCore
@testable import FountainEditor
import Testing

/// The editor side of a production revision (mockup state `rev`): changed lines marked with `*` in the revision colour,
/// the header on the sheets - display only (I2) - and the one-undo-step text edits (restores, numbering).
@MainActor @Suite struct RevisionEditorTests {
    static let locked = "INT. HALL - JOUR #1#\n\nJulie attend.\n\nJULIE\nOn y va ?\n\nEXT. RUE - NUIT #2#\n\nIl pleut.\n"

    @Test func changedLinesAreMarkedAndTheTextIsUntouched() throws {
        let c = makeEditor(Self.locked)
        c.revision = EditorRevision(baseline: Self.locked, colour: .pink, header: "PINK REVISION - 29/11/26")
        c.updateRevisionMarksNow()
        #expect(c.revisedLines.isEmpty, "identical to the locked draft: nothing marked")
        c.setSelection(NSRange(location: (c.text as NSString).range(of: "Il pleut.").location, length: 0))
        c.type(" Beaucoup.")
        c.updateRevisionMarksNow()
        let line = c.lex.lines.firstIndex { $0.raw.contains("Il pleut.") }!
        #expect(c.revisedLines == [line])
        #expect(c.text == Self.locked.replacingOccurrences(of: "Il pleut.", with: " Beaucoup.Il pleut."), "the mark is drawn, never typed")
        #expect(!c.text.contains("*"))
    }

    @Test func aDeletedLineMarksTheLineItClosedOnto() throws {
        let c = makeEditor(Self.locked)
        c.revision = EditorRevision(baseline: Self.locked, colour: .blue, header: "BLUE REVISION - 29/11/26")
        let r = (c.text as NSString).range(of: "Julie attend.\n\n")
        #expect(c.applyTextEdits([TextEdit(range: r.location..<NSMaxRange(r), replacement: "")], caret: 0, actionName: "Delete"))
        c.updateRevisionMarksNow()
        #expect(!c.revisedLines.isEmpty && c.revisedLines.count == 1)
        #expect(c.text.contains("Julie attend.") == false)
    }

    @Test func removingTheRevisionClearsTheMarks() {
        let c = makeEditor(Self.locked)
        c.revision = EditorRevision(baseline: "", colour: .blue, header: "")
        c.updateRevisionMarksNow()
        #expect(!c.revisedLines.isEmpty)
        c.revision = nil
        #expect(c.revisedLines.isEmpty)
    }

    @Test func theRevisionColourIsTheStrongTintAndWhiteUsesTheInk() {
        let c = makeEditor(Self.locked)
        let palette = PaperPalette.palette(c.options.paper)
        c.revision = EditorRevision(baseline: Self.locked, colour: .pink, header: "")
        #expect(c.revisionInk(palette) != palette.ink.nsColor)
        c.revision = EditorRevision(baseline: Self.locked, colour: .white, header: "")
        #expect(c.revisionInk(palette) == palette.ink.nsColor)
    }

    @Test func aBatchOfEditsIsOneUndoStepAndUndoRestoresTheExactText() {
        let c = makeEditor(Self.locked)
        let before = c.text
        let ns = c.text as NSString
        let batch = [
            TextEdit(range: ns.range(of: "Julie attend.").location..<(ns.range(of: "Julie attend.").location + 5), replacement: "JULIE"),
            TextEdit(range: ns.range(of: "Il pleut.").location..<(ns.range(of: "Il pleut.").location + 2), replacement: "ELLE"),
        ]
        #expect(c.applyTextEdits(batch, caret: 0, actionName: "Restore Version"))
        #expect(c.text != before)
        #expect(c.undoManager.undoActionName == "Restore Version")
        c.undoManager.undo()
        #expect(c.text == before, "ONE undo step undoes the whole batch")
        #expect(!c.undoManager.canUndo)
        c.undoManager.redo()
        #expect(c.text != before)
    }

    @Test func aWholeTextRestoreIsOneUndoStep() {
        let c = makeEditor(Self.locked)
        let now = c.text
        let edited = Self.locked.replacingOccurrences(of: "Il pleut.", with: "Il neige.") + "\nEXT. TOIT - JOUR\n\nVide.\n"
        c.load(text: edited)
        let comparison = VersionComparison(versionText: Self.locked, currentText: edited)
        #expect(c.applyTextEdits([comparison.restoreVersionEdit()], caret: 0, actionName: "Restore Version"))
        #expect(c.text == now)
        c.undoManager.undo()
        #expect(c.text == edited)
        #expect(!c.undoManager.canUndo)
    }

    @Test func anEditOutsideTheTextIsRefusedAndChangesNothing() {
        let c = makeEditor(Self.locked)
        #expect(!c.applyTextEdits([TextEdit(range: 0..<(c.text.utf16.count + 5), replacement: "x")], caret: 0, actionName: "x"))
        #expect(c.text == Self.locked && !c.undoManager.canUndo)
    }

    /// The dual-dialogue caret stays in the source and is styled like other markup (muted when markup shows, hidden when it does not).
    @Test func theDualDialogueCaretStaysInTheTextAndIsStyledAsMarkup() throws {
        let text = "INT. HALL - JOUR\n\nBRICK\nBonjour.\n\nSTEEL ^\nSalut.\n"
        for formatted in [true, false] {
            let c = makeEditor(text) { $0.formatted = formatted }
            #expect(c.text == text)
            let caret = (c.text as NSString).range(of: " ^")
            let colour = c.textStorage.attribute(.foregroundColor, at: caret.location + 1, effectiveRange: nil) as? NSColor
            let name = c.textStorage.attribute(.foregroundColor, at: (c.text as NSString).range(of: "STEEL").location, effectiveRange: nil) as? NSColor
            if formatted {
                #expect(colour == .clear, "hidden like the other forcing syntax when the formatted view is on")
            } else {
                #expect(colour != nil && colour != name, "muted, not the cue's ink")
            }
            #expect(name != nil && name != .clear)
        }
    }
}
