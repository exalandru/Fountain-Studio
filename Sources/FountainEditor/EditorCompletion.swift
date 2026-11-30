import AppKit
import FountainCore

// Autocomplete in the editor (Step 3c). The rules and the ordering are Core's (`Completion.swift`,
// port of autocomplete.ts + CodeMirror's sorting); this file is the editing side:
//
//  • WHEN it opens (as CodeMirror's `activateOnTyping`): after text typed through `insertText`; an
//    open result stays while the typed text still matches its `validFor` (only the filtering
//    changes), is asked again when it no longer does, and closes on anything that is not typing
//    (caret moved, undo, paste, focus lost, Esc). Backspace keeps an open result (and never opens one).
//  • KEYS, precedence: a visible popup wins. ↑ ↓ ⇞ ⇟ move, ↩ and ⇥ accept, Esc closes. With no popup
//    every key is exactly what it was (Final Draft ↩ / ⇥ cycling, the anticipated-cue ↩, plain
//    insertText). ⇧⇥ closes the popup and then cycles back as before.
//  • ACCEPT replaces the text from `from` to the caret by the label through the text view, as ONE
//    undo step; the file keeps nothing else (I2).
//  • The popup is a Theme-styled child window under the caret, never key, so the text view keeps
//    the focus and the keys.

/// What the tag at the right of a row says.
public enum CompletionTag: String, Sendable, CaseIterable {
    case titleKey, time, location, character, scene, transition

    public init(_ suggestion: Suggestion) {
        switch suggestion.kind {
        case .property: self = .titleKey
        case .constant: self = .time
        case .variable: self = .location
        case .function: self = .character
        case .keyword:
            self = CompletionLists.transitions.contains(suggestion.label) ? .transition : .scene
        }
    }

    /// English default; the app replaces `completionTagLabel` with its localised catalog.
    public var englishLabel: String {
        switch self {
        case .titleKey: return "Title page"
        case .time: return "Time"
        case .location: return "Location"
        case .character: return "Character"
        case .scene: return "Scene"
        case .transition: return "Transition"
        }
    }
}

public struct CompletionRow: Sendable, Equatable {
    public var text: String
    public var tag: CompletionTag
    /// UTF-16 length of the typed text when the label starts with it (shown in the accent colour).
    public var matched: Int
}

@MainActor
final class CompletionSession {
    var source: CompletionSource?
    /// Document offset where the replaced text starts.
    var from = 0
    var ranked: [RankedSuggestion] = []
    var selected = 0
    var typed = ""
    /// A change the completion made itself (or is following): selection and text notifications are not "something else happened".
    var inEdit = false
    var expectedCaret = -1
    var visible = false
    var top = 0
    /// Made once, on first use; shown and hidden after that (building it costs about as much as a keystroke).
    var panel: CompletionPanel?
    var attached = false
    var flushScheduled = false
    var resignObserver: NSObjectProtocol?
    var queries = 0
    var nanos = 0
    /// Time of the window passes (between keys).
    var flushNanos = 0
    var flushes = 0
}

extension DeskTokens {
    static let panel = PaperPalette.RGBA(0x151b24)
    static let raised = PaperPalette.RGBA(0x1c242f)
    static let line = PaperPalette.RGBA(0x232c3a)
    static let text = PaperPalette.RGBA(0xe8edf5)
}

extension FountainEditorController {
    /// Rows shown at most (the list scrolls past them).
    public static let completionMaxRows = 8

    // MARK: State (for the window, the tests and the capture)

    public var isCompletionVisible: Bool { completion.visible }

    /// Every row of the result in order (the popup shows `completionMaxRows` of them at a time).
    public var completionRows: [CompletionRow] {
        guard completion.visible else { return [] }
        return rows()
    }

    public var completionSelectedIndex: Int { completion.selected }

    /// Where the text the suggestion replaces starts (document offset), while a popup is visible.
    public var completionFrom: Int? { completion.visible ? completion.from : nil }

    /// Evaluations of the source since the controller was made, and the time they took.
    public var completionStats: (queries: Int, nanos: Int, windowPasses: Int, windowNanos: Int) {
        (completion.queries, completion.nanos, completion.flushes, completion.flushNanos)
    }

    private func rows() -> [CompletionRow] {
        let typed = completion.typed
        let n = typed.utf16.count
        let lowered = typed.lowercased()
        return completion.ranked.map { entry in
            let label = entry.suggestion.label
            let matched = n > 0 && label.lowercased().hasPrefix(lowered) ? n : 0
            return CompletionRow(text: label, tag: CompletionTag(entry.suggestion), matched: matched)
        }
    }

    // MARK: Triggers

    /// Text was inserted through the text view (typing). Never called for the paste path.
    func completionDidInsert(_ inserted: String) {
        guard options.autocomplete else { return }
        let range = textView.selectedRange()
        guard !inserted.isEmpty, !inserted.contains(where: \.isNewline), range.length == 0, !textView.hasMarkedText()
        else { closeCompletion(); return }
        refreshCompletion(typing: true)
    }

    /// Backspace: an open result stays (when its pattern still holds), none is opened.
    func completionDidDelete() {
        guard completion.source != nil else { return }
        let caret = textView.selectedRange().location
        // CodeMirror (`ActiveResult.updateFor`): backspacing at the start of the replaced text closes it.
        if textView.selectedRange().length != 0 || caret < completion.from { closeCompletion(); return }
        refreshCompletion(typing: false)
    }

    /// Explicit request (F5 / ⌥⎋, `complete:`).
    public func startCompletion() {
        guard options.autocomplete, textView.selectedRange().length == 0 else { return }
        completion.source = nil
        refreshCompletion(typing: true)
    }

    func completionSelectionChanged() {
        guard completion.source != nil, !completion.inEdit else { return }
        let r = textView.selectedRange()
        if r.length != 0 || r.location != completion.expectedCaret { closeCompletion() }
    }

    func completionTextChanged() {
        guard completion.source != nil, !completion.inEdit else { return }
        closeCompletion()
    }

    func completionReposition() {
        if completion.visible { positionCompletionPanel() }
    }

    /// Runs `body` (a paste) without the completion following it.
    func completionAroundPaste(_ body: () -> Void) {
        closeCompletion()
        let was = completion.inEdit
        completion.inEdit = true
        body()
        completion.inEdit = was
        closeCompletion()
    }

    private func refreshCompletion(typing: Bool) {
        let clock = ContinuousClock()
        let t0 = clock.now
        defer {
            completion.nanos += Self.nanos(clock.now - t0)
        }
        let caret = textView.selectedRange().location
        guard caret <= lex.utf16Count else { closeCompletion(); return }
        completion.expectedCaret = caret

        func typedText(from: Int) -> String? {
            guard caret >= from, from >= 0, caret <= textStorage.length else { return nil }
            return (textStorage.string as NSString).substring(with: NSRange(location: from, length: caret - from))
        }

        // The open result still holds: only the filtering changes (CodeMirror `checkValid`).
        if let source = completion.source, let typed = typedText(from: completion.from), source.validFor.accepts(typed) {
            applyTyped(typed)
            return
        }
        guard typing else { closeCompletion(); return }

        completion.queries += 1
        guard let found = lex.completionSource(caret: caret, index: completionIndex),
            let typed = typedText(from: found.from)
        else { closeCompletion(); return }
        completion.source = found.source
        completion.from = found.from
        applyTyped(typed, fresh: true)
    }

    /// Ranks the options for `typed` and shows / hides / updates the popup.
    private func applyTyped(_ typed: String, fresh: Bool = false) {
        guard let source = completion.source else { return }
        let previous = completion.visible && !completion.ranked.isEmpty ? completion.ranked[completion.selected].suggestion.label : nil
        completion.typed = typed
        completion.ranked = rankCompletions(source.options, typed: typed)
        // The selection stays on the same option when it is still offered (CodeMirror), else the first.
        completion.selected = previous.flatMap { p in completion.ranked.firstIndex { exactlyEqual($0.suggestion.label, p) } } ?? 0
        // Nothing left to complete (the best option is what is typed): the popup does not hold ↩.
        let nothingToAdd = completion.ranked.isEmpty || exactlyEqual(completion.ranked[completion.selected].suggestion.label, typed)
        completion.visible = !nothingToAdd
        presentCompletion()
    }

    // MARK: Keys (called by the text view)

    @discardableResult
    func completionMove(_ step: Int, page: Bool = false) -> Bool {
        guard completion.visible, !completion.ranked.isEmpty else { return false }
        let n = completion.ranked.count
        var next = completion.selected + step
        if next < 0 { next = page ? 0 : n - 1 } else if next >= n { next = page ? n - 1 : 0 }
        completion.selected = next
        presentCompletion()
        return true
    }

    /// ↩ / ⇥ / a click. False when no popup is visible: the key keeps its other meaning.
    @discardableResult
    public func acceptCompletion(at index: Int? = nil) -> Bool {
        guard completion.visible, !completion.ranked.isEmpty else { return false }
        let choice = index ?? completion.selected
        guard completion.ranked.indices.contains(choice) else { return false }
        let label = completion.ranked[choice].suggestion.label
        let caret = textView.selectedRange().location
        let from = completion.from
        guard caret >= from, caret <= textStorage.length else { closeCompletion(); return false }
        let range = NSRange(location: from, length: caret - from)
        completion.inEdit = true
        defer { completion.inEdit = false }
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        guard textView.shouldChangeText(in: range, replacementString: label) else { closeCompletion(); return false }
        textStorage.replaceCharacters(in: range, with: label)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: from + (label as NSString).length, length: 0))
        undoManager.setActionName("Complete")
        closeCompletion()
        return true
    }

    @discardableResult
    public func dismissCompletion() -> Bool {
        let was = completion.visible
        closeCompletion()
        return was
    }

    func closeCompletion() {
        guard completion.source != nil || completion.visible || completion.attached else { return }
        completion.source = nil
        completion.ranked = []
        completion.selected = 0
        completion.visible = false
        completion.top = 0
        // The window goes after the key has been handled, like it comes (ordering a window out costs milliseconds).
        if completion.attached { scheduleCompletionFlush() }
    }

    // MARK: The panel

    /// The model is up to date at once; the window follows after the key has been handled (one coalesced pass on the
    /// next turn of the run loop), so showing or moving the popup is never part of the keystroke.
    private func presentCompletion() {
        guard completion.visible else { scheduleCompletionFlush(); return }
        let max = Self.completionMaxRows
        if completion.selected < completion.top { completion.top = completion.selected }
        if completion.selected >= completion.top + max { completion.top = completion.selected - max + 1 }
        completion.top = Swift.max(0, Swift.min(completion.top, Swift.max(0, completion.ranked.count - max)))
        scheduleCompletionFlush()
    }

    private func scheduleCompletionFlush() {
        guard textView.window != nil, !completion.flushScheduled else { return }
        completion.flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushCompletionPanel() }
        }
    }

    /// Brings the window in line with the model (also what the tests call after a key).
    func flushCompletionPanel() {
        completion.flushScheduled = false
        guard completion.visible else { hideCompletionPanel(); return }
        guard let window = textView.window else { return }
        let clock = ContinuousClock()
        let t0 = clock.now
        defer {
            completion.flushNanos += Self.nanos(clock.now - t0)
            completion.flushes += 1
        }
        let max = Self.completionMaxRows
        let panel: CompletionPanel
        if let existing = completion.panel {
            panel = existing
        } else {
            panel = CompletionPanel()
            panel.list.onClick = { [weak self] row in self?.acceptCompletion(at: row) }
            panel.list.onScroll = { [weak self] delta in self?.completionScroll(delta) }
            completion.panel = panel
        }
        if !completion.attached {
            completion.attached = true
            window.addChildWindow(panel, ordered: .above)
            completion.resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeCompletion() }
            }
        }
        panel.list.configure(
            rows: rows(), selected: completion.selected, top: completion.top, maxRows: max,
            tagLabel: completionTagLabel)
        positionCompletionPanel()
        if !panel.isVisible { panel.orderFront(nil) }
    }

    private func completionScroll(_ delta: Int) {
        let max = Self.completionMaxRows
        completion.top = Swift.max(0, Swift.min(completion.top + delta, Swift.max(0, completion.ranked.count - max)))
        presentCompletion()
    }

    func hideCompletionPanel() {
        if let observer = completion.resignObserver {
            NotificationCenter.default.removeObserver(observer)
            completion.resignObserver = nil
        }
        guard completion.attached, let panel = completion.panel else { return }
        completion.attached = false
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Under the start of the replaced text; above the line when the screen has no room below.
    func positionCompletionPanel() {
        guard completion.attached, let panel = completion.panel, let window = textView.window else { return }
        var actual = NSRange()
        let at = NSRange(location: Swift.min(completion.from, textStorage.length), length: 0)
        let anchor = textView.firstRect(forCharacterRange: at, actualRange: &actual)
        guard anchor.width.isFinite, anchor != .zero else { return }
        let size = panel.list.fittingSize
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 4000, height: 3000)
        let gap: CGFloat = 6
        // The row text starts 16 pt inside the panel: it lines up with the text being completed.
        var x = anchor.minX - CompletionListView.textInset
        x = Swift.max(screen.minX + 8, Swift.min(x, screen.maxX - size.width - 8))
        var y = anchor.minY - gap - size.height
        if y < screen.minY + 8 { y = anchor.maxY + gap }
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}

// MARK: - Window and list

/// Never key, never main: the text view keeps the keyboard.
final class CompletionPanel: NSPanel {
    let list = CompletionListView()

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 100),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        appearance = NSAppearance(named: .darkAqua)
        animationBehavior = .none

        // The popover material of the mockups: a blurred sheet tinted with --panel, 1 px --line, radius 12.
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        blur.layer?.borderWidth = 1
        blur.layer?.borderColor = DeskTokens.line.nsColor.cgColor
        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.backgroundColor = DeskTokens.panel.nsColor.withAlphaComponent(0.78).cgColor
        tint.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(tint)
        blur.addSubview(list)
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: blur.leadingAnchor), tint.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            tint.topAnchor.constraint(equalTo: blur.topAnchor), tint.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: blur.leadingAnchor), list.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            list.topAnchor.constraint(equalTo: blur.topAnchor), list.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        contentView = blur
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The rows, drawn by hand: 28 pt (the S size), text at the left, the kind tag muted at the right.
@MainActor
final class CompletionListView: NSView {
    static let rowHeight: CGFloat = 28
    static let padding: CGFloat = 4
    static let textInset: CGFloat = 16
    static let font = NSFont.systemFont(ofSize: 13)
    static let tagFont = NSFont.systemFont(ofSize: 12)

    var rows: [CompletionRow] = []
    var tags: [String] = []
    var selected = 0
    var top = 0
    var maxRows = 8
    var width: CGFloat = 280
    var onClick: ((Int) -> Void)?
    var onScroll: ((Int) -> Void)?
    private var scrollRemainder: CGFloat = 0

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var visibleRows: Int { Swift.min(rows.count, maxRows) }

    override var fittingSize: NSSize {
        NSSize(width: width, height: CGFloat(visibleRows) * Self.rowHeight + 2 * Self.padding)
    }

    func configure(
        rows: [CompletionRow], selected: Int, top: Int, maxRows: Int, tagLabel: (CompletionTag) -> String
    ) {
        self.rows = rows
        self.selected = selected
        self.top = top
        self.maxRows = maxRows
        tags = rows.map { tagLabel($0.tag) }
        var textWidth: CGFloat = 0
        var tagWidth: CGFloat = 0
        for (i, row) in rows.enumerated() {
            textWidth = Swift.max(textWidth, (row.text as NSString).size(withAttributes: [.font: Self.font]).width)
            tagWidth = Swift.max(tagWidth, (tags[i] as NSString).size(withAttributes: [.font: Self.tagFont]).width)
        }
        width = Swift.max(240, Swift.min(460, ceil(textWidth + tagWidth + 2 * Self.textInset + 28)))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rowStyle = NSMutableParagraphStyle()
        rowStyle.lineBreakMode = .byTruncatingTail
        let last = Swift.min(rows.count, top + maxRows)
        guard top < last else { return }
        for index in top..<last {
            let y = Self.padding + CGFloat(index - top) * Self.rowHeight
            let rowRect = NSRect(x: Self.padding, y: y, width: bounds.width - 2 * Self.padding, height: Self.rowHeight)
            if index == selected {
                // --accent-tint, radius 8
                DeskTokens.accent.nsColor.withAlphaComponent(0.16).setFill()
                NSBezierPath(roundedRect: rowRect, xRadius: 8, yRadius: 8).fill()
            }
            let row = rows[index]
            let tagText = tags[index]
            let tagSize = (tagText as NSString).size(withAttributes: [.font: Self.tagFont])
            let tagX = bounds.width - Self.textInset - tagSize.width
            (tagText as NSString).draw(
                at: NSPoint(x: tagX, y: y + (Self.rowHeight - tagSize.height) / 2),
                withAttributes: [.font: Self.tagFont, .foregroundColor: DeskTokens.muted.nsColor])

            let attributed = NSMutableAttributedString(
                string: row.text,
                attributes: [
                    .font: Self.font, .foregroundColor: DeskTokens.text.nsColor, .paragraphStyle: rowStyle,
                ])
            if row.matched > 0, row.matched <= (row.text as NSString).length {
                attributed.addAttribute(
                    .foregroundColor, value: DeskTokens.accent.nsColor, range: NSRange(location: 0, length: row.matched))
            }
            let textHeight = attributed.size().height
            attributed.draw(
                in: NSRect(
                    x: Self.textInset, y: y + (Self.rowHeight - textHeight) / 2,
                    width: Swift.max(0, tagX - Self.textInset - 12), height: textHeight))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let index = top + Int(floor((p.y - Self.padding) / Self.rowHeight))
        guard p.y >= Self.padding, index >= top, index < Swift.min(rows.count, top + maxRows) else { return }
        onClick?(index)
    }

    override func scrollWheel(with event: NSEvent) {
        scrollRemainder += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? Self.rowHeight : 1)
        let whole = Int(scrollRemainder.rounded(.towardZero))
        if whole != 0 {
            scrollRemainder -= CGFloat(whole)
            onScroll?(-whole)
        }
    }
}
