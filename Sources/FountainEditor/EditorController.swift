import AppKit
import FountainCore
import os

/// Counters the tests and the benchmark read. Reset with `controller.resetCounters()`.
public struct EditorCounters: Sendable, Equatable {
    /// Lines restyled (attributes rewritten) since the last reset.
    public var restyledLines = 0
    /// The lines restyled by the most recent edit.
    public var lastRestyled: Range<Int> = 0..<0
    /// Lines the incremental lexer classified for the most recent edit.
    public var lastLinesClassified = 0
    /// Edits applied through `LexDocument.apply`.
    public var relexes = 0
    /// Times the lexer was rebuilt from scratch (load, resync after a mismatch).
    public var fullLexes = 0
    /// Layout fragments TextKit created (laid out) since the last reset.
    public var fragmentsCreated = 0
    /// Times the exclusion bands were replaced (invalidates layout).
    public var exclusionResets = 0
    public var planApplications = 0
    /// `NSTextView.layout` calls held back because the in-order layout was running, and viewport passes that
    /// nevertheless ran inside it (must stay 0: such a pass lays fragments out at estimated positions).
    public var heldBackLayouts = 0
    public var nestedViewportPasses = 0
    /// Chunks of the in-order layout whose first fragment did not start where the previous chunk ended (must stay 0).
    public var layoutDiscontinuities = 0
    /// Chunks of text laid out in order before a viewport (contiguous layout), and their lines.
    public var layoutExtensions = 0
    public var catchUpSlices = 0
    public var tailInvalidations = 0
    /// Time the whole-document layout at open took.
    public var openLayoutNanos = 0
    /// Extra viewport passes needed before the fragments shown covered the visible rectangle.
    public var viewportRepasses = 0
    public var layoutExtensionLines = 0
    /// Background results thrown away because a newer edit or option change superseded them.
    public var stalePlansDiscarded = 0
    /// Accumulated nanoseconds in `LexDocument.apply` and in restyling.
    public var relexNanos = 0
    public var restyleNanos = 0
    public var planApplyNanos = 0
}

/// The editor engine: a TextKit 2 `NSTextView` (one text container) over an `NSTextContentStorage`
/// whose `NSTextStorage` holds exactly the file text, plus the model that keeps its attributes and
/// page layout in step with the incremental lexer and Core's pagination.
@MainActor
public final class FountainEditorController: NSObject, NSTextStorageDelegate, NSTextLayoutManagerDelegate, NSTextContentStorageDelegate, NSTextViewDelegate {
    public let textView: FountainTextView
    public let scrollView: DeskScrollView
    public let textStorage: NSTextStorage
    public let contentStorage: NSTextContentStorage
    public let layoutManager: NSTextLayoutManager
    public let undoManager = UndoManager()

    public internal(set) var lex: LexDocument {
        didSet { spellingExceptionWords = nil }
    }
    /// Words the spell checker leaves alone (character names, locations), derived from `lex` on demand.
    var spellingExceptionWords: Set<String>?
    var columnPassPending = false
    var isSyncingWidth = false
    public internal(set) var plan = PagePlan()
    public internal(set) var counters = EditorCounters()
    public private(set) var metrics: EditorMetrics
    public var options: EditorOptions {
        didSet { if options != oldValue { optionsChanged(from: oldValue) } }
    }
    /// Called after each plan has been applied (pages, scene numbers, bands).
    public var onPlanApplied: (() -> Void)?
    /// Called when the caret moves or the text changes (the line bar listens).
    public var onSelectionOrTextChanged: (() -> Void)?
    /// Read aloud: the passage being heard, drawn under the text (never an attribute of the storage, R4).
    public var readingMark: ReadingMark? {
        didSet { if readingMark != oldValue { textView.needsDisplay = true } }
    }
    /// No caret while the script is being read aloud.
    public var hidesCaretForReading = false {
        didSet { if hidesCaretForReading != oldValue { updateCaretColour() } }
    }
    /// Called after each edit of the characters (not by `load`), once the lexed document is current.
    public var onTextChanged: (() -> Void)?
    /// Called when the sheet's left edge or width in the text view changes (window resize, room made for cards).
    public var onSheetGeometryChanged: ((_ left: CGFloat, _ width: CGFloat) -> Void)?
    var lastSheetGeometry: (CGFloat, CGFloat) = (-1, -1)

    var styler: LineStyler
    /// Per line: the paragraph is collapsed (hidden annotation / section / synopsis line, or a
    /// blank line that follows one).
    var collapsed: [Bool] = []
    /// Lines (inclusive start) of the block that stays at full contrast in focus mode.
    var focusLines: Range<Int> = 0..<0
    var isLoading = false
    var planTask: Task<Void, Never>?
    var planGeneration = 0
    var appliedPlanGeneration = -1
    var appliedGaps: [SheetGaps.Gap] = []
    var isPreparing = false {
        didSet { if !isPreparing, layoutHeldBack { layoutHeldBack = false; textView.needsLayout = true } }
    }
    var layoutHeldBack = false
    var isSettling = false
    var lastResettledTop: CGFloat = -1
    /// The line shown as a Character cue because the caret sits on the empty line below it (display only).
    var anticipatedCueLine: Int?
    /// Chunk starts and the container y the in-order layout gave them (to see a pass move them).
    var layoutProbes: [(offset: Int, y: CGFloat)] = []
    var layoutCheckpoints: [(offset: Int, y: CGFloat)] = []
    var catchUpTask: Task<Void, Never>?
    /// Markers and cards of the margin notes (D13), a layer over the text view.
    let notesLayer = NotesLayerView(frame: .zero)
    /// The peek of a ⌘-click (plan step 5): resolver, card, popover.
    let peek = PeekPresenter()
    /// Progress of a foreground layout that is long enough to show an indicator (nil: finished).
    public var onLayoutProgress: ((Double?) -> Void)?
    /// Text was laid out in order since the viewport last settled (a pass that ran before may sit at an estimate).
    var layoutExtendedSinceSettle = false
    /// End (UTF-16 offset, container y) of the contiguous layout that is valid under the current plan.
    var layoutValidOffset = 0
    var layoutValidY: CGFloat = 0
    var lastViewportTop: CGFloat = 0
    nonisolated let sheetGaps = SheetGaps()
    var lastCaretLine = 0
    /// Production revision shown in the margin (display only, I2): the locked draft, its colour and header. Setting it
    /// computes the revised lines in the background; the marks are drawn by the view, never part of the text.
    public var revision: EditorRevision? {
        didSet { if revision != oldValue { revisionChanged() } }
    }
    /// 0-based source lines that differ from the locked draft.
    public internal(set) var revisedLines = Set<Int>()
    /// Called when `revisedLines` changed (the window's inspector follows).
    public var onRevisionMarksChanged: (() -> Void)?
    var revisionTask: Task<Void, Never>?
    var revisionGeneration = 0
    /// The caret is in the title block (or the author asked to edit it): its source lines are shown.
    var titleRevealed = false
    /// An explicit request (click on the drawn title page, command) that holds until the caret has been in the block.
    var titleEditRequested = false

    let signposter = OSSignposter(subsystem: "io.fountainstudio.editor", category: "edit")

    /// Completion values of the last page plan applied (what the parse worker gives CodeMirror), and the popup state.
    public internal(set) var completionIndex = CompletionIndex()
    let completion = CompletionSession()
    /// The words of the tag at the right of a popup row; the app puts its localised catalog here.
    public var completionTagLabel: (CompletionTag) -> String = { $0.englishLabel }

    /// Sheet gaps on or off. Off only for measurements: without them page breaks reduce to the
    /// explicit spacing and long paragraphs flow across the gap between sheets.
    public var usesSheetGaps = true

    /// Computes a page plan from a snapshot. Runs in a detached task, off the main actor (the
    /// default); tests replace it to control timing.
    public typealias PlanComputer = @Sendable (LexDocument, [Bool], PlanOptions) async -> PagePlan
    public var planComputer: PlanComputer = { doc, hidden, options in
        await Task.detached(priority: .userInitiated) {
            PlanDiagnostics.record(onMainThread: (pthread_main_np() != 0))
            return makePagePlan(document: doc, hidden: hidden, options: options)
        }.value
    }

    /// Debounce between the last edit and the pagination recompute.
    public var planDelay: Duration = .milliseconds(150)

    public init(text: String, options: EditorOptions = EditorOptions(), frame: NSRect = NSRect(x: 0, y: 0, width: 900, height: 700)) {
        self.options = options
        self.metrics = EditorMetrics(format: options.format)
        self.styler = LineStyler(options: options, metrics: EditorMetrics(format: options.format))
        self.lex = LexDocument(text: "")

        let contentStorage = NSTextContentStorage()
        let layoutManager = PagedLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 36 * EditorMetrics.defaultEm, height: 10_000_000))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layoutManager.textContainer = container
        let textView = FountainTextView(frame: frame, textContainer: container)
        self.textView = textView
        self.contentStorage = contentStorage
        self.layoutManager = layoutManager
        self.textStorage = contentStorage.textStorage ?? NSTextStorage()
        let scroll = DeskScrollView(frame: frame)
        self.scrollView = scroll
        super.init()

        textView.controller = self
        scroll.onTile = { [weak self] in self?.syncTextViewWidth() }
        textView.delegate = self
        layoutManager.delegate = self
        contentStorage.delegate = self
        textStorage.delegate = self
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false  // switched on while the sheet does not fit (`wantedTextViewWidth`)
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = true
        scroll.documentView = textView
        scroll.contentView.postsBoundsChangedNotifications = true
        // A scroll is seen here before TextKit reacts to it: the text down to the new viewport is laid
        // out in order first (D20). `viewportBounds(for:)` covers every other trigger of a pass.
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clipBoundsChanged() }
        }
        textView.configureForScreenplay()
        scroll.minMagnification = ZoomSteps.minimum
        scroll.maxMagnification = ZoomSteps.maximum
        applyPalette()
        load(text: text)
        if options.zoom != 1 { applyZoom() }
    }

    // MARK: Text

    /// The text exactly as held by the storage (UTF-16 identical to the file's decoded text).
    public var text: String { textStorage.string }

    /// The bytes of the current text: what a Save writes (I2).
    public func encodedBytes() -> [UInt8] { Array(textStorage.string.utf8) }

    /// Replaces the whole text (open). Resets undo, selection and counters.
    public func load(text: String) {
        isLoading = true
        defer { isLoading = false }
        closeCompletion()
        dismissPeek()
        completionIndex = CompletionIndex()
        textStorage.beginEditing()
        textStorage.setAttributedString(NSAttributedString(string: text))
        textStorage.endEditing()
        lex = LexDocument(text: text)
        counters.fullLexes += 1
        plan = PagePlan()
        plan.linesPerPage = metrics.linesPerPage
        collapsed = Array(repeating: false, count: lex.lines.count)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        restyleAll()
        isLoading = false
        applyGeometry()
        updateCaretColour()
        refreshNoteViews()
        undoManager.removeAllActions()
        schedulePlan(immediately: false)
        if revision != nil { scheduleRevisionMarks(immediately: true) }
        onSelectionOrTextChanged?()
    }

    public func resetCounters() { counters = EditorCounters() }

    // MARK: Options

    /// The caret is not drawn on a hidden line (the title block shown as a title page, a hidden section / note line): its
    /// 0.01 pt row would leave a stray dot at the top left of the sheet.
    func updateCaretColour() {
        let line = lineIndex(containing: min(textView.selectedRange().location, lex.utf16Count))
        let hidden = line < collapsed.count && collapsed[line] && textView.selectedRange().length == 0
        let wanted = hidden || hidesCaretForReading ? NSColor.clear : DeskTokens.accent.nsColor
        if textView.insertionPointColor != wanted { textView.insertionPointColor = wanted }
    }

    func applyPalette() {
        let palette = PaperPalette.palette(options.paper)
        updateCaretColour()
        textView.selectedTextAttributes = [.backgroundColor: palette.selection.nsColor]
        scrollView.backgroundColor = DeskTokens.bg.nsColor
        textView.needsDisplay = true
    }

    private func optionsChanged(from old: EditorOptions) {
        let formatChanged = options.format != old.format
        if formatChanged { metrics = EditorMetrics(format: options.format) }
        styler = LineStyler(options: options, metrics: metrics)
        applyPalette()
        let restyleNeeded =
            old.paper != options.paper
            || old.showBoneyard != options.showBoneyard || old.showSynopses != options.showSynopses
            || old.showSections != options.showSections || old.formatted != options.formatted
            || old.focus != options.focus || formatChanged
        if restyleNeeded {
            if options.focus { focusLines = currentBlock() }
            restyleAll()
        }
        // Hiding or showing marks, sections, synopses or the boneyard changes how lines wrap and how tall they are: the
        // frames TextKit holds (and the valid-layout watermark) belong to the other display and must be laid out again.
        if old.formatted != options.formatted || old.showBoneyard != options.showBoneyard
            || old.showSynopses != options.showSynopses || old.showSections != options.showSections
        {
            layoutValidOffset = 0
            layoutValidY = 0
            layoutCheckpoints.removeAll(keepingCapacity: true)
            layoutProbes.removeAll(keepingCapacity: true)
            invalidateLayoutTail(from: 0)
            scheduleCatchUp()
        }
        let planNeeded =
            formatChanged || old.showSections != options.showSections
            || old.showSynopses != options.showSynopses || old.showBoneyard != options.showBoneyard
        if planNeeded { schedulePlan(immediately: true) }
        if old.zoom != options.zoom { applyZoom() }
        applyGeometry()
        if options.typewriter && !old.typewriter { scrollCaretToTypewriterPosition() }
        if old.showNotes != options.showNotes || old.focus != options.focus { notesDisplayChanged() }
        textView.needsDisplay = true
    }

    // MARK: Styling

    static func nanos(_ d: Duration) -> Int {
        Int(d.components.seconds) * 1_000_000_000 + Int(d.components.attoseconds / 1_000_000_000)
    }

    func lineIndex(containing offset: Int) -> Int {
        LineBarModel.lineIndex(in: lex.lines, containing: offset)
    }

    func paragraphRange(_ j: Int) -> NSRange {
        let lines = lex.lines
        let from = lines[j].from
        let end = j + 1 < lines.count ? lines[j + 1].from : lex.units.count
        return NSRange(location: from, length: end - from)
    }

    /// Annotations that intersect the line, as (kind, range).
    private func annotationRanges(of line: LexedLine) -> (hidden: [NSRange], notes: [NSRange], bones: [NSRange]) {
        var hidden: [NSRange] = []
        var notes: [NSRange] = []
        var bones: [NSRange] = []
        let anns = lex.annotations
        // First annotation that ends after the line start.
        var lo = 0
        var hi = anns.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if anns[mid].range.to <= line.from { lo = mid + 1 } else { hi = mid }
        }
        var k = lo
        while k < anns.count, anns[k].range.from < line.to || (anns[k].range.from == line.to && line.from == line.to) {
            let a = anns[k]
            let from = max(a.range.from, line.from)
            let to = min(a.range.to, line.to)
            if to > from {
                let r = NSRange(location: from, length: to - from)
                let hide = a.kind == .note ? true : !options.showBoneyard  // notes are never laid out in the page (D13)
                if hide { hidden.append(r) } else if a.kind == .note { notes.append(r) } else { bones.append(r) }
            }
            k += 1
        }
        return (hidden, notes, bones)
    }

    /// Whether the line shows nothing: a hidden section/synopsis, or only hidden annotations.
    private func isHiddenWhole(_ line: LexedLine, hidden: [NSRange]) -> Bool {
        if line.kind == .section && !options.showSections { return true }
        if line.kind == .synopsis && !options.showSynopses { return true }
        guard !hidden.isEmpty else { return false }
        let units = lex.units
        var covered = [Bool](repeating: false, count: line.to - line.from)
        for r in hidden { for p in r.location..<(r.location + r.length) { covered[p - line.from] = true } }
        for p in line.from..<line.to where !covered[p - line.from] {
            let u = units[p]
            if u != 0x20 && u != 0x09 && u != 0x0D { return false }
        }
        return true
    }

    func isBlankSource(_ j: Int) -> Bool {
        let line = lex.lines[j]
        let units = lex.units
        for p in line.from..<line.to {
            let u = units[p]
            if u != 0x20 && u != 0x09 && u != 0x0D { return false }
        }
        return true
    }

    /// Collapsed flag of line `j`, given the flags of the earlier lines (`collapsed[k]` valid for k < j).
    /// A blank line right after hidden lines collapses when a blank line precedes the hidden group,
    /// so hiding a note between two blank lines leaves one blank line, as the paginator counts.
    private func computeCollapsed(_ j: Int, whole: Bool) -> Bool {
        if whole { return true }
        let lines = lex.lines
        // The title block is displayed as a title page (drawn by the view); its source lines show only while
        // the caret is in it.
        if lines[j].kind == .titlePageKey || lines[j].kind == .titlePageValue { return !titleRevealed }
        guard lines[j].kind == .empty, j > 0 else { return false }
        // A second blank line in a row is not a row of the printed page: the paginator puts one blank line
        // between elements whatever the author typed. Collapsing it (display only, the bytes stay) keeps the
        // text where the paginator counted it; a real script has such lines everywhere.
        // ("Blank" is what the source holds: a line with a note or boneyard only is lexed `.empty` too.)
        if isBlankSource(j), isBlankSource(j - 1) { return true }
        guard collapsed[j - 1] else { return false }
        var k = j - 1
        while k >= 0, collapsed[k] { k -= 1 }
        return k < 0 || lines[k].kind == .empty
    }

    func spacing(for line: Int) -> Double { plan.lineSpacing[line] ?? 0 }

    func styleInput(_ j: Int, collapsedFlag: Bool, whole: Bool? = nil) -> LineStyleInput {
        let line = lex.lines[j]
        let ann = annotationRanges(of: line)
        return LineStyleInput(
            line: line, collapsed: collapsedFlag, hiddenRanges: ann.hidden, noteRanges: ann.notes,
            boneyardRanges: ann.bones, spacingAfterEm: spacing(for: j + 1),
            dim: options.focus && !focusLines.contains(j),
            displayKind: anticipatedCueLine == j ? .character : nil)
    }

    /// Rewrites the attributes of lines `range` (and the collapsed flags of the same lines).
    func restyle(_ range: Range<Int>) {
        let n = lex.lines.count
        let lo = max(range.lowerBound, 0)
        let hi = min(range.upperBound, n)
        guard lo < hi else { return }
        let state = signposter.beginInterval("restyle")
        let clock = ContinuousClock()
        let t0 = clock.now
        defer { counters.restyleNanos += Self.nanos(clock.now - t0) }
        textStorage.beginEditing()
        for j in lo..<hi {
            let line = lex.lines[j]
            let ann = annotationRanges(of: line)
            let whole = isHiddenWhole(line, hidden: ann.hidden)
            let flag = computeCollapsed(j, whole: whole)
            collapsed[j] = flag
            let input = LineStyleInput(
                line: line, collapsed: flag, hiddenRanges: ann.hidden, noteRanges: ann.notes,
                boneyardRanges: ann.bones, spacingAfterEm: spacing(for: j + 1),
                dim: options.focus && !focusLines.contains(j),
                displayKind: anticipatedCueLine == j ? .character : nil)
            let pr = paragraphRange(j)
            textStorage.setAttributes(styler.base(input), range: pr)
            for (r, attrs) in styler.runs(input) where r.length > 0 && r.location >= pr.location && NSMaxRange(r) <= NSMaxRange(pr) {
                textStorage.addAttributes(attrs, range: r)
            }
        }
        textStorage.endEditing()
        signposter.endInterval("restyle", state)
        counters.restyledLines += hi - lo
        counters.lastRestyled = lo..<hi
    }

    func restyleAll() {
        let n = lex.lines.count
        if collapsed.count != n { collapsed = Array(repeating: false, count: n) }
        let wasLoading = isLoading
        isLoading = true
        restyle(0..<n)
        isLoading = wasLoading
        counters.lastRestyled = 0..<n
    }

    // MARK: NSTextStorageDelegate: the edit path

    public nonisolated func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated { self.didEditCharacters(editedRange: editedRange, delta: delta) }
    }

    func didEditCharacters(editedRange: NSRange, delta: Int) {
        guard !isLoading else { return }
        defer { onTextChanged?() }
        completionTextChanged()
        if editedRange.location <= layoutValidOffset, layoutValidOffset > 0 { layoutValidOffset = max(layoutValidOffset + delta, editedRange.location) }
        // (From the start of the line above the edit: the edited paragraph is laid out again and may move.)
        let editedFrom = max(editedRange.location - 200, 0)
        layoutCheckpoints.removeAll { $0.offset >= editedFrom }
        layoutProbes.removeAll { $0.offset >= editedFrom }
        defer { scheduleCatchUp() }
        let state = signposter.beginInterval("edit")
        defer { signposter.endInterval("edit", state) }
        let oldLength = editedRange.length - delta
        guard oldLength >= 0 else { resync(); return }
        let replacement = (textStorage.string as NSString).substring(with: editedRange)
        let oldRange = editedRange.location..<(editedRange.location + oldLength)
        guard oldRange.upperBound <= lex.utf16Count else { resync(); return }

        let relex = signposter.beginInterval("relex")
        let clock = ContinuousClock()
        let t0 = clock.now
        let result = lex.apply(TextEdit(range: oldRange, replacement: replacement))
        counters.relexNanos += Self.nanos(clock.now - t0)
        signposter.endInterval("relex", relex)
        guard lex.utf16Count == textStorage.length else { resync(); return }
        counters.relexes += 1
        counters.lastLinesClassified = result.stats.linesClassified

        // Keep the per-line tables aligned with the new line numbering.
        let lineDelta = result.lineDelta
        if lineDelta != 0 {
            let at = result.changedLines.lowerBound
            if lineDelta > 0 {
                collapsed.insert(contentsOf: Array(repeating: false, count: lineDelta), at: min(at, collapsed.count))
            } else {
                let remove = min(-lineDelta, max(collapsed.count - at, 0))
                collapsed.removeSubrange(at..<(at + remove))
            }
            shiftLineTables(from: result.changedLines.upperBound, by: lineDelta, changedFrom: at)
        }
        if collapsed.count != lex.lines.count { collapsed = Array(repeating: false, count: lex.lines.count) }

        let startLine = lineIndex(containing: editedRange.location)
        let endLine = lineIndex(containing: NSMaxRange(editedRange))
        var lo = min(result.changedLines.lowerBound, startLine)
        var hi = max(result.changedLines.upperBound, endLine + 1)
        if result.changedLines.isEmpty { lo = startLine; hi = endLine + 1 }
        lo = max(lo - 1, 0)
        hi = min(hi + 1, lex.lines.count)
        restyle(lo..<hi)
        if options.focus {
            let block = currentBlock()
            if block != focusLines {
                let old = focusLines
                focusLines = block
                restyleDiff(old, block, excluding: lo..<hi)
            }
        }
        refreshAnticipatedCue()
        schedulePlan(immediately: false)
        if revision != nil { scheduleRevisionMarks() }
    }

    /// The line above an empty caret line, when it is a cue the lexer reads as Action only for want of a
    /// next line, is drawn as a Character (centred) while the caret is there. Attributes only.
    func refreshAnticipatedCue() {
        let range = textView.selectedRange()
        var cue: Int?
        if range.length == 0, !lex.lines.isEmpty {
            let i = lineIndex(containing: min(range.location, lex.utf16Count))
            if i > 0, lex.lines[i].kind == .empty, LineBarModel.anticipatesCharacter(lex, line: i - 1) { cue = i - 1 }
        }
        guard cue != anticipatedCueLine else { return }
        let old = anticipatedCueLine
        anticipatedCueLine = cue
        for j in [old, cue].compactMap({ $0 }) where j < lex.lines.count { restyle(j..<(j + 1)) }
    }

    func shiftLineTables(from upper: Int, by delta: Int, changedFrom: Int) {
        func shifted(_ d: [Int: Double]) -> [Int: Double] {
            var out: [Int: Double] = [:]
            for (k, v) in d {
                if k < changedFrom { out[k] = v } else if k >= upper { out[k + delta] = v }
            }
            return out
        }
        plan.lineSpacing = shifted(plan.lineSpacing)
        var lines: [Int] = []
        var numbers: [String] = []
        for (l, n) in zip(plan.sceneLines, plan.sceneNumbers) {
            if l < changedFrom { lines.append(l); numbers.append(n) } else if l >= upper { lines.append(l + delta); numbers.append(n) }
        }
        plan.sceneLines = lines
        plan.sceneNumbers = numbers
    }

    /// The text storage and the lexer disagree (a batched edit): rebuild from the storage. Never
    /// expected in normal use; counted.
    func resync() {
        lex = LexDocument(text: textStorage.string)
        counters.fullLexes += 1
        collapsed = Array(repeating: false, count: lex.lines.count)
        restyleAll()
        schedulePlan(immediately: false)
    }

    func restyleDiff(_ a: Range<Int>, _ b: Range<Int>, excluding done: Range<Int>) {
        for range in [a, b] {
            let lo = max(range.lowerBound, 0)
            let hi = min(range.upperBound, lex.lines.count)
            guard lo < hi else { continue }
            var j = lo
            while j < hi {
                if done.contains(j) { j += 1; continue }
                var k = j
                while k < hi, !done.contains(k) { k += 1 }
                restyle(j..<k)
                j = k
            }
        }
    }

    // MARK: Focus

    /// The block around the caret: contiguous non-empty visible lines.
    func currentBlock() -> Range<Int> {
        let lines = lex.lines
        guard !lines.isEmpty else { return 0..<0 }
        let caret = textView.selectedRange().location
        let j = lineIndex(containing: min(caret, lex.utf16Count))
        if lines[j].kind == .empty { return j..<(j + 1) }
        var lo = j
        var hi = j + 1
        while lo > 0, lines[lo - 1].kind != .empty { lo -= 1 }
        while hi < lines.count, lines[hi].kind != .empty { hi += 1 }
        return lo..<hi
    }

    // MARK: Selection

    /// Number of leading source lines that are title block (`Key: value` and their continuation lines).
    var titleLineCount: Int {
        var n = 0
        while n < lex.lines.count, lex.lines[n].kind == .titlePageKey || lex.lines[n].kind == .titlePageValue { n += 1 }
        return n
    }

    /// Reveal or fold the title block's source lines when the caret enters or leaves it.
    func updateTitleReveal() {
        let n = titleLineCount
        var inside = false
        if n > 0 {
            // The block and the line after it (where a new key is typed).
            let end = n < lex.lines.count ? lex.lines[n].to : lex.utf16Count
            inside = textView.selectedRange().location <= end
        }
        if titleEditRequested { if inside { titleEditRequested = false } else { inside = true } }
        guard inside != titleRevealed else { return }
        titleRevealed = inside
        restyle(0..<min(n + 3, lex.lines.count))
        schedulePlan(immediately: true)
        textView.needsDisplay = true
    }

    /// Shows the title block's source lines and puts the caret on the first (click on the drawn title page).
    public func editTitlePage() {
        guard titleLineCount > 0 else { return }
        titleEditRequested = true
        updateTitleReveal()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.window?.makeFirstResponder(textView)
    }

    func selectionDidChange() {
        guard !isLoading else { return }
        completionSelectionChanged()
        updateTitleReveal()
        if options.focus {
            let block = currentBlock()
            if block != focusLines {
                let old = focusLines
                focusLines = block
                restyleDiff(old, block, excluding: 0..<0)
            }
        }
        refreshAnticipatedCue()
        lastCaretLine = lineIndex(containing: min(textView.selectedRange().location, lex.utf16Count))
        updateCaretColour()
        textView.needsDisplay = true
        onSelectionOrTextChanged?()
        if options.typewriter { scrollCaretToTypewriterPosition() }
    }

    // MARK: NSTextContentStorageDelegate: French typography (print fix B)

    /// A plain space before `?` `!` `:` `;` `»` or after `«` must not be a line-break opportunity (`isFrenchGlueSpace`, the
    /// rule the paginator wraps with). TextKit 2 has no line-break hook, so the PARAGRAPH IT LAYS OUT shows those spaces as
    /// no-break spaces (U+00A0, one UTF-16 unit, one Courier cell): the characters in the storage - the file, I2 - are
    /// untouched, offsets are identical, copy gives the original text. Only paragraphs that contain such a space are replaced.
    /// Switch of the display substitution (tests prove the witness fails without it).
    public nonisolated(unsafe) static var displaysFrenchGlue = true

    public nonisolated func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        nonisolated(unsafe) var result: NSTextParagraph?
        guard Self.displaysFrenchGlue else { return nil }
        MainActor.assumeIsolated {
            let ns = textStorage.string as NSString
            guard range.length > 1, NSMaxRange(range) <= ns.length else { return }
            var units = [unichar](repeating: 0, count: range.length)
            ns.getCharacters(&units, range: range)
            // Cheap test first: a space next to one of the marks.
            var found = false
            for i in 0..<(units.count - 1) {
                if units[i] == 0x20 {
                    switch units[i + 1] { case 0x3F, 0x21, 0x3A, 0x3B, 0xBB: found = true; default: break }
                } else if units[i] == 0xAB, units[i + 1] == 0x20 { found = true }
                if found { break }
            }
            guard found else { return }
            let display = textStorage.attributedSubstring(from: range).mutableCopy() as! NSMutableAttributedString
            for offset in frenchGlueSpaceOffsets(String(decoding: units, as: UTF16.self)) {
                display.replaceCharacters(in: NSRange(location: offset, length: 1), with: "\u{00A0}")
            }
            result = NSTextParagraph(attributedString: display)
        }
        return result
    }

    // MARK: NSTextLayoutManagerDelegate

    public nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = PagedFragment(textElement: textElement, range: textElement.elementRange)
        fragment.sheetGaps = sheetGaps
        MainActor.assumeIsolated { self.counters.fragmentsCreated += 1 }
        return fragment
    }
}


/// Where the default plan computation ran (witness that it is never the main thread).
public enum PlanDiagnostics {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var flags: [Bool] = []

    static func record(onMainThread: Bool) {
        lock.lock()
        flags.append(onMainThread)
        lock.unlock()
    }

    /// One entry per plan computed by the default computer since the last `reset()`.
    public static var computations: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return flags
    }

    public static func reset() {
        lock.lock()
        flags = []
        lock.unlock()
    }
}

/// The editor's scroll view. The text view is as wide as the clip (never narrower than the sheet) and the sideways scroller
/// exists only while the magnified sheet does not fit: both depend on the clip's width, which AppKit changes in `tile()`
/// without always posting a bounds change (a scroller style flip overlay <-> legacy takes 15 pt, a scroller toggling, the
/// zoom). The controller therefore re-checks the invariant after every tile.
@MainActor
public final class DeskScrollView: NSScrollView {
    var onTile: (() -> Void)?

    public override func tile() {
        super.tile()
        onTile?()
    }
}
