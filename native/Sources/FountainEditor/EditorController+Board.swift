import AppKit
import FountainCore

extension FountainEditorController {
    /// The Board / Timeline reorder (I4): moves scene `id` in front of or behind scene `anchorID` as text
    /// edits on the document, in ONE undo step through the editor's own undo manager. The scenes are
    /// resolved against the text as it is now (the board can be one analysis behind it); nil when an id
    /// no longer exists or the drop changes nothing. Returns the new offset of the moved heading.
    @discardableResult
    public func moveScene(id: String, relativeTo anchorID: String, after: Bool, actionName: String = "Move Scene") -> Int? {
        let screenplay = parseScreenplay(lex)
        guard let from = screenplay.scenes.firstIndex(where: { $0.id == id }),
            let anchor = screenplay.scenes.firstIndex(where: { $0.id == anchorID }),
            let plan = planSceneDrop(
                source: screenplay.source, scenes: screenplay.scenes.map(\.range), from: from,
                slot: after ? .after(anchor) : .before(anchor))
        else { return nil }
        return apply(plan: plan, actionName: actionName) ? plan.caret : nil
    }

    /// Applies a plan whose edits are in the coordinates of the current text, as one undo step. The edits
    /// are applied from the end of the text backwards so that each one keeps the others' offsets valid.
    @discardableResult
    func apply(plan: SceneMovePlan, actionName: String) -> Bool {
        applyTextEdits(plan.changes, caret: plan.caret, actionName: actionName)
    }

    /// Applies a batch of edits given in the coordinates of the CURRENT text (non-overlapping), as ONE undo step through
    /// the editor's undo manager (I4): the Board's reorder, the production numbering, a version restore. The caret goes
    /// to `caret` (clamped). False, and nothing changed, when an edit lies outside the text or the view refuses it.
    @discardableResult
    public func applyTextEdits(_ changes: [TextEdit], caret: Int, actionName: String) -> Bool {
        let length = textStorage.length
        let edits = changes.sorted { $0.range.lowerBound > $1.range.lowerBound }
        guard edits.allSatisfy({ $0.range.upperBound <= length }) else { return false }
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        for edit in edits {
            let range = NSRange(location: edit.range.lowerBound, length: edit.range.count)
            guard textView.shouldChangeText(in: range, replacementString: edit.replacement) else { return false }
            textStorage.replaceCharacters(in: range, with: edit.replacement)
            textView.didChangeText()
        }
        textView.setSelectedRange(NSRange(location: min(max(caret, 0), textStorage.length), length: 0))
        undoManager.setActionName(actionName)
        return true
    }
}
