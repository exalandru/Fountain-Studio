import AppKit
import FountainCore

/// The script view: a TextKit 2 `NSTextView` that draws the desk, the paper sheets, page numbers,
/// scene numbers and the current-scene bar itself (outside the text storage, I2).
@MainActor
public final class FountainTextView: NSTextView {
    weak var controller: FountainEditorController?

    func configureForScreenplay() {
        isRichText = true  // attributes are ours; pastes are restricted to plain text below
        importsGraphics = false
        allowsImageEditing = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        smartInsertDeleteEnabled = false
        usesFindBar = false
        isVerticallyResizable = false  // the frame height comes from the page model (applyGeometry)
        isHorizontallyResizable = false
        // The width is the editor's (`applyGeometry`): the visible width, but never narrower than the sheet.
        autoresizingMask = []
        drawsBackground = true
        textContainerInset = .zero
        isEditable = true
        isSelectable = true
        isFieldEditor = false
    }

    // The view owns no undo stack of its own: the controller's manager is shared with the
    // document later (I4).
    public override var undoManager: UndoManager? { controller?.undoManager }

    public override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    public override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    public override var isFlipped: Bool { true }

    // The text column sits 9 em (1.5 in) inside a page that is centred in the view.
    public override var textContainerOrigin: NSPoint {
        guard let m = controller?.metrics else { return .zero }
        let pageLeft = controller?.pageLeft(width: bounds.width) ?? 0
        return NSPoint(x: pageLeft + m.leftMarginEm * m.em, y: m.deskTop + m.topMarginEm * m.em)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        needsDisplay = true
        // The page is centred in the view, so a new width moves the text column. TextKit places the fragments of the
        // viewport from the container origin at its last pass and only passes again when the live resize ends: the
        // sheets (drawn here) followed the window but the text stayed where it was. Pass again now, at every width
        // the window takes during the drag.
        if widthChanged, window != nil { controller?.columnMoved() }
        controller?.refreshNoteViews()
        controller?.completionReposition()
    }

    /// In typewriter mode the caret line stays where the mode puts it, whatever AppKit's own
    /// "make the caret visible" would do.
    public override func scrollRangeToVisible(_ range: NSRange) {
        if controller?.options.typewriter == true {
            controller?.scrollCaretToTypewriterPosition()
            return
        }
        super.scrollRangeToVisible(range)
    }

    /// A click on a line the fragment drew below a sheet gap is mapped back to where TextKit laid
    /// that line out (hit testing knows nothing of the offset).
    ///
    /// First of all, the peek (plan step 5): a ⌘-click on a sheet's name is consumed as its peek (`PeekGesture`); any
    /// other click is AppKit's, unchanged (⌘-click / ⌘-drag keep the discontiguous selection), and closes a peek that is
    /// shown once AppKit has handled it (the page moves back only after the caret is where the author clicked).
    public override func mouseDown(with event: NSEvent) {
        if let controller, event.type == .leftMouseDown, controller.routePeek(event) { return }
        let closesPeek = controller?.peekIsShown == true
        defer { if closesPeek { controller?.dismissPeek() } }
        if let controller, event.type == .leftMouseDown, controller.plan.title != nil, !controller.titleRevealed {
            // The drawn title page: a click edits its source lines.
            let p = convert(event.locationInWindow, from: nil)
            let m = controller.metrics
            let pageLeft = controller.pageLeft(width: bounds.width)
            if NSRect(x: pageLeft, y: m.pageTop(0), width: m.pageWidth, height: m.pageHeight).contains(p) {
                controller.editTitlePage()
                return
            }
        }
        if let controller, event.type == .leftMouseDown {
            let p = convert(event.locationInWindow, from: nil)
            let origin = textContainerOrigin
            let container = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
            if let fragment = controller.layoutManager.textLayoutFragment(for: container) as? PagedFragment {
                let y = fragment.unshifted(drawnY: container.y)
                if y != container.y {
                    let moved = convert(NSPoint(x: p.x, y: y + origin.y), to: nil)
                    if let e = NSEvent.mouseEvent(
                        with: event.type, location: moved, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                        windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                        clickCount: event.clickCount, pressure: event.pressure)
                    {
                        super.mouseDown(with: e)
                        return
                    }
                }
            }
        }
        super.mouseDown(with: event)
    }

    // MARK: Keys

    // A visible completion popup wins ↩ and ⇥ (and ↑ ↓ ⇞ ⇟ Esc); with none, every key is what it was:
    // the Final Draft element cycling and the anticipated-cue ↩ below, the plain edit otherwise.

    public override func insertTab(_ sender: Any?) {
        if controller?.acceptCompletion() == true { return }
        if controller?.cycleElement() == true { return }
        super.insertTab(sender)
    }

    public override func insertNewline(_ sender: Any?) {
        if controller?.acceptCompletion() == true { return }
        if controller?.openNextElement() == true { return }
        super.insertNewline(sender)
    }

    public override func insertBacktab(_ sender: Any?) {
        controller?.dismissCompletion()
        if controller?.cycleElement(backwards: true) == true { return }
        super.insertBacktab(sender)
    }

    public override func moveUp(_ sender: Any?) {
        if controller?.completionMove(-1) == true { return }
        super.moveUp(sender)
    }

    public override func moveDown(_ sender: Any?) {
        if controller?.completionMove(1) == true { return }
        super.moveDown(sender)
    }

    public override func pageUp(_ sender: Any?) {
        if controller?.completionMove(-FountainEditorController.completionMaxRows, page: true) == true { return }
        super.pageUp(sender)
    }

    public override func pageDown(_ sender: Any?) {
        if controller?.completionMove(FountainEditorController.completionMaxRows, page: true) == true { return }
        super.pageDown(sender)
    }

    public override func cancelOperation(_ sender: Any?) {
        if controller?.dismissCompletion() == true { return }
        if controller?.dismissPeek() == true { return }
        super.cancelOperation(sender)
    }

    /// Typing closes the peek (a ⌘ shortcut such as ⌘C does not).
    public override func keyDown(with event: NSEvent) {
        if let controller, controller.peekIsShown, !event.modifierFlags.contains(.command) { controller.dismissPeek() }
        super.keyDown(with: event)
    }

    /// F5 / ⌥⎋: ask for suggestions at the caret.
    public override func complete(_ sender: Any?) {
        controller?.startCompletion()
    }

    /// Typing opens / updates the popup (CodeMirror's `activateOnTyping`).
    public override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard let controller else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let text = (insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? ""
        controller.completion.inEdit = true
        super.insertText(insertString, replacementRange: replacementRange)
        controller.completion.inEdit = false
        controller.completionDidInsert(text)
    }

    public override func deleteBackward(_ sender: Any?) {
        guard let controller else {
            super.deleteBackward(sender)
            return
        }
        controller.completion.inEdit = true
        super.deleteBackward(sender)
        controller.completion.inEdit = false
        controller.completionDidDelete()
    }

    public override func paste(_ sender: Any?) {
        guard let controller else { super.paste(sender); return }
        controller.completionAroundPaste { super.paste(sender) }
    }

    public override func pasteAsPlainText(_ sender: Any?) {
        guard let controller else { super.pasteAsPlainText(sender); return }
        controller.completionAroundPaste { super.pasteAsPlainText(sender) }
    }

    public override func resignFirstResponder() -> Bool {
        controller?.dismissCompletion()
        return super.resignFirstResponder()
    }

    // MARK: Viewport layout

    /// AppKit lays the view out (`NSTextView.layout` runs a viewport pass) from inside TextKit calls that our
    /// in-order layout makes, when a layout request is pending (intermittent: it depends on whether a display
    /// cycle ran in between). That pass lays the viewport out at an ESTIMATED position in the middle of the
    /// in-order layout and the fragments it creates stay in it (D20). While the in-order layout runs the pass is
    /// held back and asked for again afterwards (`FountainEditorController.endPreparing`).
    public override func layout() {
        if let controller, controller.isPreparing {
            controller.layoutHeldBack = true
            controller.counters.heldBackLayouts += 1
            return
        }
        super.layout()
    }

    /// Asked at the start of every viewport pass: the text down to the viewport is laid out in order first.
    public override func viewportBounds(for textViewportLayoutController: NSTextViewportLayoutController) -> CGRect {
        let bounds = super.viewportBounds(for: textViewportLayoutController)
        controller?.prepareLayout(forViewport: bounds)
        return controller?.viewportKeepingText(bounds) ?? bounds
    }

    /// After a pass: when the fragments shown do not cover the visible rectangle (the pass anchored at an
    /// estimate), pass again with the frames that are real now.
    public override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(controller)
        if self.controller?.isPreparing == true { self.controller?.counters.nestedViewportPasses += 1 }
        self.controller?.refreshNoteViews()
        self.controller?.settleAfterPass()
    }

    // MARK: Selection (never inside hidden text)

    public override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool
    ) {
        guard let controller else {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
            return
        }
        let previous = selectedRange()
        let adjusted = ranges.map { NSValue(range: controller.adjustedSelection($0.rangeValue, previous: previous)) }
        super.setSelectedRanges(adjusted, affinity: affinity, stillSelecting: stillSelectingFlag)
        if !stillSelectingFlag { controller.selectionDidChange() }
    }

    // MARK: Drawing

    public override func drawBackground(in rect: NSRect) {
        guard let controller, let context = NSGraphicsContext.current?.cgContext else {
            super.drawBackground(in: rect)
            return
        }
        controller.drawDesk(in: rect, context: context, view: self)
    }
}

// MARK: - Drawing (desk, sheets, margins)

extension FountainEditorController {
    /// Frames (view space) of the laid-out paragraphs of the viewport: first source line -> (minY, maxY).
    struct ViewportFrames {
        var byLine: [Int: (minY: CGFloat, maxY: CGFloat)] = [:]
        var firstOffset = 0
        var endOffset = 0
        var top: CGFloat = 0
        var bottom: CGFloat = 0
    }

    func viewportFrames(visible: NSRect) -> ViewportFrames {
        var out = ViewportFrames()
        out.top = visible.minY
        out.bottom = visible.maxY
        guard let range = layoutManager.textViewportLayoutController.viewportRange else {
            out.endOffset = 0
            return out
        }
        let origin = textView.textContainerOrigin
        let docStart = contentStorage.documentRange.location
        out.firstOffset = contentStorage.offset(from: docStart, to: range.location)
        out.endOffset = contentStorage.offset(from: docStart, to: range.endLocation)
        layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { fragment in
            let start = self.contentStorage.offset(from: docStart, to: fragment.rangeInElement.location)
            if start > out.endOffset { return false }
            let frame = fragment.layoutFragmentFrame
            let first = fragment.textLineFragments.first?.typographicBounds ?? CGRect(x: 0, y: 0, width: 0, height: frame.height)
            let line = self.lineIndex(containing: start)
            // The first line may have been carried below a sheet gap by the fragment.
            let carried = (fragment as? PagedFragment)?.lineShifts().first ?? 0
            out.byLine[line] = (frame.minY + first.minY + carried + origin.y, frame.maxY + origin.y)
            return true
        }
        return out
    }

    func drawDesk(in dirty: NSRect, context: CGContext, view: FountainTextView) {
        let palette = PaperPalette.palette(options.paper)
        DeskTokens.bg.nsColor.setFill()
        dirty.fill()

        let m = metrics
        let pageLeft = pageLeft(width: view.bounds.width)
        let contentLeft = pageLeft + m.leftMarginEm * m.em
        let first = max(0, Int(floor((dirty.minY - m.deskTop) / m.stride)))
        let last = min(plan.pageCount - 1, Int(floor((dirty.maxY - m.deskTop) / m.stride)))
        guard first <= last else { return }

        // The same fixed line height the text lines use, so a label sits on the baseline of the
        // text row it occupies ((MORE), NAME (CONT'D)) instead of ~4 pt lower.
        let rowStyle = NSMutableParagraphStyle()
        rowStyle.minimumLineHeight = m.em
        rowStyle.maximumLineHeight = m.em
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: EditorFonts.font(size: m.em, bold: false, italic: false),
            .foregroundColor: palette.ink.nsColor,
            .paragraphStyle: rowStyle,
        ]
        for d in first...last {
            let rect = NSRect(x: pageLeft, y: m.pageTop(d), width: m.pageWidth, height: m.pageHeight)
            context.saveGState()
            // 0 8px 24px -6px rgba(0,0,0,.6): sheet shadow, then the 1px edge.
            context.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: NSColor.black.withAlphaComponent(0.55).cgColor)
            let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            palette.paper.nsColor.setFill()
            path.fill()
            context.restoreGState()
            palette.paper.nsColor.setFill()
            path.fill()
            palette.edge.nsColor.setStroke()
            let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            edge.lineWidth = 1
            edge.stroke()

            if d == 0, let title = plan.title, !titleRevealed {
                drawTitlePage(title, in: rect, palette: palette)
            }
            if revision != nil, !(d == 0 && plan.title != nil && !titleRevealed) { drawRevisionHeader(on: rect, palette: palette) }
            if d < plan.pageLabels.count, let label = plan.pageLabels[d] {
                let r = NSRect(x: rect.maxX - 6 * m.em - 80, y: rect.minY + 3 * m.em, width: 80, height: m.em * 1.2)
                let p = NSMutableParagraphStyle()
                p.minimumLineHeight = m.em
                p.maximumLineHeight = m.em
                p.alignment = .right
                var a = labelAttrs
                a[.paragraphStyle] = p
                (label as NSString).draw(in: r, withAttributes: a)
            }
            // (MORE) and NAME (CONT'D) occupy the lines the paginator reserved for them.
            if d < plan.endsWithMore.count, plan.endsWithMore[d] {
                let y = m.contentTop(d) + CGFloat(m.linesPerPage - 1) * m.em
                ("(MORE)" as NSString).draw(
                    at: NSPoint(x: contentLeft + 6 * m.em + 0, y: y), withAttributes: labelAttrs)
            }
            if let text = plan.continuedText[d] {
                ("\(text)" as NSString).draw(
                    at: NSPoint(x: contentLeft + 13.2 * m.em, y: m.contentTop(d)), withAttributes: labelAttrs)
            }
        }

        drawReadingMark(context: context, dirty: dirty)
        let frames = viewportFrames(visible: dirty)
        drawCurrentSceneBar(frames: frames, pageLeft: pageLeft, context: context, dirty: dirty)
        if options.showSceneNumbers { drawSceneNumbers(frames: frames, contentLeft: contentLeft, palette: palette) }
        drawRevisionMarks(frames: frames, contentLeft: contentLeft, palette: palette)
    }

    /// The title page, laid out as the PDF does: `TitleBlock.lines` (Core) is the one layout, in em.
    func drawTitlePage(_ t: TitleBlock, in sheet: NSRect, palette: PaperPalette) {
        let em = metrics.em
        for line in t.lines(format: metrics.format, cellWidth: CellWidthProvider.shared.function) where !line.text.isEmpty {
            let p = NSMutableParagraphStyle()
            p.alignment = line.alignment == .center ? .center : (line.alignment == .right ? .right : .left)
            p.minimumLineHeight = em
            p.maximumLineHeight = em
            p.lineBreakMode = .byClipping
            let a: [NSAttributedString.Key: Any] = [
                .font: EditorFonts.font(size: em, bold: line.bold, italic: false), .foregroundColor: palette.ink.nsColor,
                .paragraphStyle: p,
            ]
            (line.text as NSString).draw(
                in: NSRect(x: sheet.minX + CGFloat(line.xEm) * em, y: sheet.minY + CGFloat(line.yEm) * em, width: CGFloat(line.widthEm) * em, height: em),
                withAttributes: a)
        }
    }

    private func drawSceneNumbers(frames: ViewportFrames, contentLeft: CGFloat, palette: PaperPalette) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: EditorFonts.font(size: metrics.em, bold: false, italic: false),
            .foregroundColor: palette.faint.nsColor,
        ]
        for (line, number) in zip(plan.sceneLines, plan.sceneNumbers) {
            guard let f = frames.byLine[line], line < lex.lines.count, !collapsed[line] else { continue }
            (number as NSString).draw(at: NSPoint(x: contentLeft - 4.8 * metrics.em, y: f.minY), withAttributes: attrs)
            // A locked script carries its numbers in both margins (mockup `rev`, UI-DIRECTION).
            if revision != nil {
                (number as NSString).draw(at: NSPoint(x: contentLeft + (metrics.columnWidthEm + 3.4) * metrics.em, y: f.minY), withAttributes: attrs)
            }
        }
    }

    /// The current scene's bar in the gutter, one segment per sheet (the mockup's `.curscene`).
    private func drawCurrentSceneBar(frames: ViewportFrames, pageLeft: CGFloat, context: CGContext, dirty: NSRect) {
        guard !options.focus, !plan.sceneLines.isEmpty, !lex.lines.isEmpty else { return }
        let lines = lex.lines
        let caretLine = min(lastCaretLine, lines.count - 1)
        // Scene containing the caret: the last scene heading at or before the caret line.
        var idx = -1
        var lo = 0
        var hi = plan.sceneLines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if plan.sceneLines[mid] <= caretLine { lo = mid + 1 } else { hi = mid }
        }
        idx = lo - 1
        guard idx >= 0 else { return }
        let startLine = plan.sceneLines[idx]
        var endLine = (idx + 1 < plan.sceneLines.count ? plan.sceneLines[idx + 1] : lines.count) - 1
        while endLine > startLine, lines[endLine].kind == .empty || collapsed[endLine] { endLine -= 1 }
        guard startLine < lines.count, endLine < lines.count else { return }

        var top: CGFloat
        var bottom: CGFloat
        if lines[startLine].from < frames.firstOffset {
            top = frames.top
        } else if let f = frames.byLine[startLine] {
            top = f.minY
        } else { return }
        if lines[endLine].from >= frames.endOffset {
            bottom = frames.bottom
        } else if let f = frames.byLine[endLine] {
            bottom = f.maxY
        } else { return }
        if bottom <= top { return }

        let m = metrics
        let x = pageLeft + 1.6 * m.em
        DeskTokens.accent.nsColor.withAlphaComponent(0.85).setFill()
        for d in 0..<plan.pageCount {
            let a = max(top, m.contentTop(d))
            let b = min(bottom, m.contentBottom(d))
            if b > a, NSRect(x: x, y: a, width: 3, height: b - a).intersects(dirty) {
                NSBezierPath(roundedRect: NSRect(x: x, y: a, width: 3, height: b - a), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }
}
