import AppKit
import FountainCore

// Margin notes (D13, mockup state `notes`). A `[[note]]` is never laid out in the page (the layout hides it with
// attributes, exactly like Show Notes off did: pagination = print, I2 bytes untouched). It is shown as
//  * a `text.bubble` marker in the page's right margin at the annotated line, and
//  * with room on the desk (inspector hidden): a card beside the page, aligned with its line, editable;
//    otherwise a click on the marker opens the same card in a popover.
// The markers and cards are views over the text view (`NotesLayerView`), so they scroll with the page and are
// reconciled with the viewport after each viewport pass.

/// A `[[…]]` note of the text, in document order.
public struct MarginNote: Equatable, Sendable {
    /// Position among the notes of the document.
    public var index: Int
    /// UTF-16 range of the whole note, brackets included.
    public var range: NSRange
    /// The note's text as the card shows it (white space trimmed).
    public var text: String
    /// The part of the note a card edit replaces: `text` inside the brackets, outer white space kept.
    public var core: NSRange
}

enum NoteMetrics {
    static let cardWidth: CGFloat = 230
    /// Between the page's right edge and the card (the mockup's `left: calc(100% + 28px)`).
    static let gap: CGFloat = 28
    /// Desk room kept at the right of the page when cards are shown (the mockup's `padding-right: 270px`).
    static let reserve: CGFloat = 270
    static let marker: CGFloat = 22
}

extension FountainEditorController {
    /// Every note of the text. The lexer already found them; cheap enough to build on demand.
    public var marginNotes: [MarginNote] {
        var out: [MarginNote] = []
        let ns = textStorage.string as NSString
        for a in lex.annotations where a.kind == .note && a.range.to <= ns.length && a.range.to - a.range.from >= 4 {
            let whole = NSRange(location: a.range.from, length: a.range.to - a.range.from)
            guard ns.character(at: a.range.from) == 0x5B, ns.character(at: a.range.to - 1) == 0x5D, ns.character(at: a.range.to - 2) == 0x5D else { continue }
            let inner = NSRange(location: a.range.from + 2, length: a.range.to - a.range.from - 4)
            let text = ns.substring(with: inner)
            let lead = text.prefix { $0.isWhitespace || $0.isNewline }.utf16.count
            let core: NSRange
            if lead == inner.length {
                core = NSRange(location: inner.location, length: 0)
            } else {
                let trail = text.reversed().prefix { $0.isWhitespace || $0.isNewline }.map { $0.utf16.count }.reduce(0, +)
                core = NSRange(location: inner.location + lead, length: inner.length - lead - trail)
            }
            out.append(MarginNote(index: out.count, range: whole, text: ns.substring(with: core), core: core))
        }
        return out
    }

    /// Cards are shown beside the page (otherwise a marker opens a popover). Set by the shell: the inspector is hidden.
    public var notesBesideThePage: Bool {
        get { notesLayer.besidePage }
        set {
            guard notesLayer.besidePage != newValue else { return }
            notesLayer.besidePage = newValue
            notesDisplayChanged()
        }
    }

    /// Cards are on the desk now: asked for, there is no Focus, no peek card holds the desk, and the desk has room for them.
    func notesCardsActive(width: CGFloat) -> Bool {
        options.showNotes && !options.focus && notesLayer.besidePage && !peek.onDesk && width - NoteMetrics.reserve >= metrics.pageWidth
    }

    /// Left edge of the sheet in the text view; the page moves left to make room for the cards (the mockup's `.noins`),
    /// or for the peek card (`.pkmode`, 340 instead of 270).
    func pageLeft(width: CGFloat) -> CGFloat {
        let reserve = peek.onDesk ? PeekMetrics.reserve : (notesCardsActive(width: width) ? NoteMetrics.reserve : 0)
        return max(0, (width - metrics.pageWidth - reserve) / 2)
    }

    func notesDisplayChanged() {
        textView.invalidateTextContainerOrigin()
        textView.needsDisplay = true
        refreshNoteViews()
    }

    // MARK: Placement

    private struct Placement {
        var note: MarginNote
        /// View-space top of the annotated row.
        var lineTop: CGFloat
    }

    /// The notes whose position is inside the viewport, with the y of the row they annotate.
    private func visibleNotePlacements() -> [Placement] {
        guard let range = layoutManager.textViewportLayoutController.viewportRange else { return [] }
        let docStart = contentStorage.documentRange.location
        let first = contentStorage.offset(from: docStart, to: range.location)
        let end = contentStorage.offset(from: docStart, to: range.endLocation)
        let origin = textView.textContainerOrigin
        var out: [Placement] = []
        for note in marginNotes where note.range.location >= first && note.range.location < end {
            guard let loc = contentStorage.location(docStart, offsetBy: note.range.location) else { continue }
            var top: CGFloat?
            layoutManager.enumerateTextSegments(in: NSTextRange(location: loc), type: .standard, options: []) { _, frame, _, _ in
                top = frame.minY
                return false
            }
            if let top { out.append(Placement(note: note, lineTop: top + origin.y)) }
        }
        return out
    }

    // MARK: Views

    /// Brings the markers and cards in step with the text and the viewport. Cheap: only the notes of the viewport.
    func refreshNoteViews() {
        guard !isLoading, !isPreparing else { return }
        let layer = notesLayer
        let width = textView.bounds.width
        let cards = notesCardsActive(width: width)
        // In the host's (unzoomed, unscrolled) coordinates: the floating bars of the shell sit under the sheet's column.
        let mag = scrollView.magnification
        let geometry = ((pageLeft(width: width) - scrollView.contentView.bounds.minX) * mag, metrics.pageWidth * mag)
        if geometry != lastSheetGeometry {
            lastSheetGeometry = geometry
            onSheetGeometryChanged?(geometry.0, geometry.1)
            completionReposition()
        }
        if cards != layer.cardsShown {
            layer.cardsShown = cards
            textView.invalidateTextContainerOrigin()
            textView.needsDisplay = true
        }
        layer.attach(to: textView)
        if peek.onDesk { placePeekCard() }
        guard options.showNotes, !options.focus else {
            layer.reconcile([], cardsShown: false, controller: self)
            return
        }
        let pageLeft = pageLeft(width: width)
        var specs: [NotesLayerView.Spec] = []
        var nextFree = -CGFloat.infinity
        for p in visibleNotePlacements() {
            let marker = NSRect(
                x: pageLeft + metrics.pageWidth - 1.5 * metrics.em - NoteMetrics.marker,
                y: p.lineTop + metrics.em / 2 - NoteMetrics.marker / 2, width: NoteMetrics.marker, height: NoteMetrics.marker)
            var card = NSRect(x: pageLeft + metrics.pageWidth + NoteMetrics.gap, y: p.lineTop - 8, width: NoteMetrics.cardWidth, height: 0)
            if cards {
                card.size.height = layer.cardHeight(for: p.note.text)
                if card.minY < nextFree { card.origin.y = nextFree }
                nextFree = card.maxY + 6
            }
            specs.append(.init(note: p.note, marker: marker, card: cards ? card : nil))
        }
        layer.reconcile(specs, cardsShown: cards, controller: self)
    }

    // MARK: Actions

    /// Puts the caret on the note in the text. The note stays hidden in the page (a revealed raw `[[…]]` would take
    /// rows the paginator does not count): the caret goes to the nearest visible position, the note's start.
    public func placeCaret(onNote index: Int) {
        let notes = marginNotes
        guard index < notes.count else { return }
        textView.setSelectedRange(NSRange(location: notes[index].range.location, length: 0))
    }

    /// Replaces the text of a note (a card edit): one undo step, the brackets and the white space around the text stay.
    @discardableResult
    public func setNoteText(index: Int, to new: String) -> Bool {
        let notes = marginNotes
        guard index < notes.count else { return false }
        let clean = FountainEditorController.sanitizedNoteText(new)
        let core = notes[index].core
        if (textStorage.string as NSString).substring(with: core) == clean { return true }
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        guard textView.shouldChangeText(in: core, replacementString: clean) else { return false }
        textStorage.replaceCharacters(in: core, with: clean)
        textView.didChangeText()
        undoManager.setActionName("Edit Note")
        return true
    }

    /// A note cannot hold `]]` (it would end the note) or a blank line (it would end the paragraph).
    static func sanitizedNoteText(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "]]", with: "] ]")
        while t.contains("\n\n") { t = t.replacingOccurrences(of: "\n\n", with: "\n") }
        return t
    }

    /// A click on the marker of note `index`: the card beside the page takes the caret, or the popover opens.
    func markerClicked(_ index: Int) {
        placeCaret(onNote: index)
        if notesLayer.cardsShown {
            notesLayer.focusCard(index)
        } else {
            notesLayer.showPopover(for: index, controller: self)
        }
    }

    /// Frames (text view space) of the markers shown, for tests and the captures.
    public var noteMarkerFrames: [NSRect] { notesLayer.markerFrames }
    public var noteCardFrames: [NSRect] { notesLayer.cardFrames }
    public var noteCardTexts: [String] { notesLayer.cardTexts }

    /// Index of the first note with a marker in the viewport (captures).
    public var notesLayerFirstMarker: Int? { notesLayer.firstMarkerIndex }

    /// Opens the popover of a note (what a click on its marker does while the inspector is open).
    public func showNotePopover(index: Int) {
        notesLayer.showPopover(for: index, controller: self)
    }
}

// MARK: - The layer over the text view

@MainActor
final class NotesLayerView: NSView {
    struct Spec {
        var note: MarginNote
        var marker: NSRect
        var card: NSRect?
    }

    var besidePage = false
    var cardsShown = false
    private var markers: [Int: NoteMarkerView] = [:]
    private var cards: [Int: NoteCardView] = [:]
    private var connectors: [Int: NoteConnectorView] = [:]
    private var popover: NSPopover?
    private var measure: NoteCardView?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }

    var firstMarkerIndex: Int? { markers.keys.min() }
    var popoverIsShown: Bool { popover?.isShown ?? false }
    func closePopover() { popover?.close(); popover = nil }
    var markerFrames: [NSRect] { markers.values.map(\.frame).sorted { $0.minY < $1.minY } }
    var cardFrames: [NSRect] { cards.values.map(\.frame).sorted { $0.minY < $1.minY } }
    var cardTexts: [String] { cards.sorted { $0.key < $1.key }.map { $0.value.editor.string } }

    func attach(to textView: NSView) {
        if superview !== textView {
            removeFromSuperview()
            textView.addSubview(self, positioned: .above, relativeTo: nil)
        } else if textView.subviews.last !== self {
            textView.addSubview(self, positioned: .above, relativeTo: nil)
        }
        if frame != textView.bounds { frame = textView.bounds }
    }

    func cardHeight(for text: String) -> CGFloat {
        if measure == nil { measure = NoteCardView(width: NoteMetrics.cardWidth) }
        return measure!.height(for: text)
    }

    func reconcile(_ specs: [Spec], cardsShown shown: Bool, controller: FountainEditorController) {
        let wanted = Set(specs.map(\.note.index))
        for (i, v) in markers where !wanted.contains(i) { v.removeFromSuperview(); markers[i] = nil }
        for (i, v) in cards where !wanted.contains(i) || !shown {
            // A card that is being edited stays (the text is where the user is typing).
            if v.isEditing && wanted.contains(i) && shown { continue }
            v.removeFromSuperview(); cards[i] = nil
        }
        for (i, v) in connectors where !wanted.contains(i) || !shown { v.removeFromSuperview(); connectors[i] = nil }
        for spec in specs {
            let i = spec.note.index
            let marker = markers[i] ?? {
                let m = NoteMarkerView()
                m.onClick = { [weak controller] in controller?.markerClicked(m.noteIndex) }
                addSubview(m)
                markers[i] = m
                return m
            }()
            marker.noteIndex = i
            if marker.frame != spec.marker { marker.frame = spec.marker }
            guard shown, let cardFrame = spec.card else { continue }
            let card = cards[i] ?? {
                let c = NoteCardView(width: NoteMetrics.cardWidth)
                c.onEdit = { [weak controller, weak c] text in
                    guard let c, let controller else { return }
                    controller.setNoteText(index: c.noteIndex, to: text)
                }
                c.onFocus = { [weak controller, weak c] in
                    guard let c else { return }
                    controller?.placeCaret(onNote: c.noteIndex)
                }
                c.undoProvider = { [weak controller] in controller?.undoManager }
                addSubview(c)
                cards[i] = c
                return c
            }()
            card.noteIndex = i
            card.setText(spec.note.text)
            if card.frame != cardFrame { card.frame = cardFrame }
            let link = connectors[i] ?? {
                let c = NoteConnectorView()
                addSubview(c, positioned: .below, relativeTo: card)
                connectors[i] = c
                return c
            }()
            let linkFrame = NSRect(x: spec.marker.maxX, y: cardFrame.minY + 14, width: cardFrame.minX - spec.marker.maxX - 2, height: 1)
            if link.frame != linkFrame { link.frame = linkFrame }
        }
    }

    func focusCard(_ index: Int) {
        guard let card = cards[index] else { return }
        card.window?.makeFirstResponder(card.editor)
        card.editor.setSelectedRange(NSRange(location: (card.editor.string as NSString).length, length: 0))
    }

    func showPopover(for index: Int, controller: FountainEditorController) {
        guard let marker = markers[index] ?? nil else { return }
        popover?.close()
        let notes = controller.marginNotes
        guard index < notes.count else { return }
        let card = NoteCardView(width: NoteMetrics.cardWidth)
        card.noteIndex = index
        card.setText(notes[index].text)
        card.onEdit = { [weak controller, weak card] text in
            guard let card, let controller else { return }
            controller.setNoteText(index: card.noteIndex, to: text)
        }
        card.undoProvider = { [weak controller] in controller?.undoManager }
        let height = card.height(for: notes[index].text)
        let holder = NSViewController()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: NoteMetrics.cardWidth + 20, height: height + 20))
        card.frame = NSRect(x: 10, y: 10, width: NoteMetrics.cardWidth, height: height)
        content.addSubview(card)
        holder.view = content
        let p = NSPopover()
        p.behavior = .transient
        p.animates = false
        p.contentViewController = holder
        p.contentSize = content.frame.size
        p.appearance = NSAppearance(named: .darkAqua)
        popover = p
        p.show(relativeTo: marker.bounds, of: marker, preferredEdge: .maxX)
        DispatchQueue.main.async { [weak card] in
            guard let card else { return }
            card.window?.makeFirstResponder(card.editor)
            card.editor.setSelectedRange(NSRange(location: (card.editor.string as NSString).length, length: 0))
        }
    }
}

// MARK: - Marker, card, connector

/// The `text.bubble` marker in the right margin (the mockup's `.nmark`).
@MainActor
final class NoteMarkerView: NSView {
    var noteIndex = 0
    var onClick: (() -> Void)?

    private static let glyph: NSImage? = {
        guard let base = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Note")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        else { return nil }
        let tint = DeskTokens.warn.nsColor
        return NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        DeskTokens.warn.nsColor.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        if let glyph = Self.glyph {
            let s = glyph.size
            glyph.draw(in: NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

/// The thin line from the marker to the card (the mockup's `.mnote::before`).
@MainActor
final class NoteConnectorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        DeskTokens.warn.nsColor.withAlphaComponent(0.45).setFill()
        bounds.fill()
    }
}

/// The text of a note, editable (`.mnote`: 230 wide, `--panel`, 1 px line, 2 px warn border on the left, 13 / 1.45 text).
@MainActor
final class NoteCardView: NSView, NSTextViewDelegate {
    let editor = NoteTextView(frame: .zero)
    var noteIndex = 0
    var onEdit: ((String) -> Void)?
    var onFocus: (() -> Void)?
    var undoProvider: (() -> UndoManager?)? { didSet { editor.undoProvider = undoProvider } }
    private let width: CGFloat
    private static let padding = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 12)
    private static let lineHeight: CGFloat = 13 * 1.45
    private var applying = false

    var isEditing: Bool { window?.firstResponder === editor }

    init(width: CGFloat) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 40))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor(srgbRed: 0x15 / 255, green: 0x1b / 255, blue: 0x24 / 255, alpha: 1).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(srgbRed: 0x1a / 255, green: 0x21 / 255, blue: 0x2b / 255, alpha: 1).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.4
        layer?.shadowRadius = 1.5
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.allowsUndo = false
        editor.isEditable = true
        editor.isSelectable = true
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.size = NSSize(width: width - Self.padding.left - Self.padding.right, height: 1_000_000)
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.insertionPointColor = DeskTokens.warn.nsColor
        editor.delegate = self
        editor.onFocus = { [weak self] in self?.onFocus?() }
        editor.typingAttributes = Self.attributes
        addSubview(editor)
        applyEditorFrame(height: 20)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private static var attributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        return [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: DeskTokens.muted.nsColor, .paragraphStyle: p,
        ]
    }

    override func draw(_ dirtyRect: NSRect) {
        // The 2 px warn border on the left (inside the rounded corners).
        DeskTokens.warn.nsColor.setFill()
        let r = NSRect(x: 0, y: 0, width: 2, height: bounds.height)
        NSBezierPath(roundedRect: r, xRadius: 1, yRadius: 1).fill()
    }

    private func applyEditorFrame(height: CGFloat) {
        editor.frame = NSRect(
            x: Self.padding.left, y: Self.padding.top, width: width - Self.padding.left - Self.padding.right, height: height)
    }

    /// Height of the card for `text`.
    func height(for text: String) -> CGFloat {
        let attributed = NSAttributedString(string: text.isEmpty ? " " : text, attributes: Self.attributes)
        let box = attributed.boundingRect(
            with: NSSize(width: width - Self.padding.left - Self.padding.right, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(max(box.height, Self.lineHeight)) + Self.padding.top + Self.padding.bottom
    }

    /// Shows the note's text (not while the user is typing in it, unless the text changed from outside, e.g. an undo).
    func setText(_ text: String) {
        guard editor.string != text else { return }
        applying = true
        let selection = editor.selectedRange()
        editor.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
        let length = (text as NSString).length
        editor.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        applying = false
        let h = height(for: text)
        applyEditorFrame(height: h - Self.padding.top - Self.padding.bottom)
        if abs(frame.height - h) > 0.5 { setFrameSize(NSSize(width: frame.width, height: h)) }
    }

    func textDidChange(_ notification: Notification) {
        guard !applying else { return }
        let clean = FountainEditorController.sanitizedNoteText(editor.string)
        if clean != editor.string {
            applying = true
            let sel = editor.selectedRange()
            editor.textStorage?.setAttributedString(NSAttributedString(string: clean, attributes: Self.attributes))
            editor.setSelectedRange(NSRange(location: min(sel.location + 1, (clean as NSString).length), length: 0))
            applying = false
        }
        onEdit?(clean)
    }
}

/// The text view of a card: a click puts the caret on the note in the text, undo is the document's.
@MainActor
final class NoteTextView: NSTextView {
    var onFocus: (() -> Void)?
    var undoProvider: (() -> UndoManager?)?
    override var undoManager: UndoManager? { undoProvider?() ?? super.undoManager }
    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }
    override func insertNewline(_ sender: Any?) { insertNewlineIgnoringFieldEditor(sender) }
}
