import AppKit
import FountainCore

// Page plan scheduling, geometry, selection over hidden text, typewriter, line bar actions.
extension FountainEditorController {
    // MARK: Pagination off the keystroke path

    /// Recomputes the page plan in the background after `planDelay` (or at once) and applies the
    /// result on the main actor if no newer request exists. The displayed breaks converge to
    /// `paginateScreenplay`'s result.
    func schedulePlan(immediately: Bool) {
        planGeneration += 1
        let generation = planGeneration
        planTask?.cancel()
        let delay = immediately ? Duration.zero : planDelay
        let compute = planComputer
        planTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            if Task.isCancelled { return }
            // The snapshot is taken here, after the debounce, not at every keystroke: holding a
            // copy of the lexed document while the user types would make each edit copy it.
            guard let self, self.planGeneration == generation else { return }
            let doc = self.lex
            let hidden = self.collapsed
            let planOptions = PlanOptions(
                format: self.options.format, showNotes: false,
                showSections: self.options.showSections, showSynopses: self.options.showSynopses)
            // Pure function of the snapshot, never on the main actor.
            let result = await compute(doc, hidden, planOptions)
            guard !Task.isCancelled, self.planGeneration == generation else {
                self.counters.stalePlansDiscarded += 1
                return
            }
            self.appliedPlanGeneration = generation
            self.apply(plan: result)
        }
    }

    /// Computes and applies the plan synchronously (tests, benchmark, capture).
    public func computePlanNow() {
        planTask?.cancel()
        planGeneration += 1
        appliedPlanGeneration = planGeneration
        let planOptions = PlanOptions(
            format: options.format, showNotes: false, showSections: options.showSections,
            showSynopses: options.showSynopses)
        apply(plan: makePagePlan(document: lex, hidden: collapsed, options: planOptions))
    }

    /// True when the displayed plan was computed from the current text and options.
    public var isPlanCurrent: Bool { appliedPlanGeneration == planGeneration }

    /// Waits until the background plan has been applied. The signal is `isPlanCurrent`; the bound is only a
    /// safety net against a plan that never arrives (a main actor shared with other work, e.g. parallel
    /// tests on a loaded machine, can delay it by far more than 30 s without anything being wrong).
    public func waitForPlan(timeout: Duration = .seconds(600)) async {
        let deadline = ContinuousClock.now + timeout
        while !isPlanCurrent && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func apply(plan new: PagePlan) {
        let clock = ContinuousClock()
        let t0 = clock.now
        defer { counters.planApplyNanos += Self.nanos(clock.now - t0) }
        let old = plan
        plan = new
        completionIndex = new.completions
        applyGaps()
        // Paragraph spacing is the page break. TextKit does not move paragraphs it laid out before when
        // the spacing above them changes, so the contiguous valid layout ends at the first line that
        // changed (D20); what lies below is laid out again when it is about to be shown.
        var changed: [Int] = []
        for j in lex.lines.indices {
            let from = lex.lines[j].from
            guard from < textStorage.length else { continue }
            let have = (textStorage.attribute(.paragraphStyle, at: from, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? 0
            if abs(Double(have) - spacing(for: j + 1) * Double(metrics.em)) > 0.01 { changed.append(j) }
        }
        var first = changed.first
        // Paragraphs that straddle a gap carry their own offsets (PagedFragment): the lines whose split
        // state changed are laid out again as well.
        let splitChanged = old.splitLines.symmetricDifference(new.splitLines).filter { $0 < lex.lines.count }
        if let s = splitChanged.min() { first = min(first ?? s, s) }
        if let first {
            dropLayoutValidity(toLine: first)
            for j in changed { restyle(j..<(j + 1)) }
            for j in splitChanged.sorted() where !changed.contains(j) { restyle(j..<(j + 1)) }
            invalidateLayoutTail(from: lex.lines[min(first, lex.lines.count - 1)].from)
            settleViewport()
        }
        applyGeometry()
        scheduleCatchUp()
        counters.planApplications += 1
        textView.needsDisplay = true
        updateCaretColour()
        refreshNoteViews()
        onPlanApplied?()
    }

    // MARK: Contiguous layout (D20)

    /// TextKit 2 lays out a viewport from an anchor it estimates from the cached frames of the whole
    /// document, and gives the anchor the estimated position. Sheets are drawn at fixed positions
    /// from the plan, so the text must sit at its real position: before a viewport is laid out, the
    /// text from the end of the contiguous valid layout down to the viewport is laid out in order
    /// (each chunk first invalidated: a fragment that exists may have been placed from an estimate or
    /// under an older plan), so that TextKit finds real frames. `layoutValidOffset` / `layoutValidY`
    /// are the end of that contiguous layout, measured from the top of the document.
    func prepareLayout(forViewport bounds: CGRect) {
        guard !isLoading, !isPreparing, !lex.lines.isEmpty else { return }
        isPreparing = true
        defer { isPreparing = false }
        // A big move drops the fragments TextKit holds away from the viewport (measured: 6506 -> 107
        // after a backward move; a jump then anchors at an estimate), so the valid layout starts again
        // from the top: laid out in order down to this viewport now, on to the end by the catch-up.
        let moved = bounds.minY - lastViewportTop
        if moved < -bounds.height * 1.2 || moved > bounds.height * 1.2
            || (bounds.minY > layoutValidY && layoutValidOffset < textStorage.length)
        {
            layoutValidOffset = 0
            layoutValidY = 0
            layoutCheckpoints.removeAll(keepingCapacity: true)
            invalidateLayoutTail(from: 0)
        }
        lastViewportTop = bounds.minY
        extendContiguousLayout(
            toY: bounds.maxY + bounds.height * 0.5, orThroughOffset: nil, progressThreshold: LayoutProgressPolicy.jumpThreshold)
        recordProbes(visTop: bounds.minY, visBottom: bounds.maxY)
        scheduleCatchUp()
    }

    /// Advances the valid layout towards the end of the document in slices of at most 4 ms, one after
    /// the other with a pause of 1 ms in between, so a key waits for at most one slice. Runs while the
    /// user types (the next slice comes after the key's display) and when idle, until the valid end is
    /// the end of the document. D21: the cost is accepted that every laid-out fragment below the caret
    /// makes each later keystroke slower (TextKit updates them at every edit).
    func scheduleCatchUp() {
        guard catchUpTask == nil, !isLoading, layoutValidOffset < textStorage.length else { return }
        catchUpTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.layoutValidOffset < self.textStorage.length {
                self.catchUpSlice()
                try? await Task.sleep(for: .milliseconds(1))
            }
            self?.catchUpTask = nil
        }
    }

    func catchUpSlice() {
        guard !isLoading, !isPreparing, !lex.lines.isEmpty else { return }
        isPreparing = true
        defer { isPreparing = false }
        extendContiguousLayout(toY: .greatestFiniteMagnitude, orThroughOffset: nil, lineChunk: 20, budget: .milliseconds(4))
        counters.catchUpSlices += 1
    }

    /// Open: the page plan is computed here and the whole document is laid out in order before the
    /// first display. Measured in release on 120 pages; when it is predicted to take longer than 150 ms
    /// `onNeedsIndicator` is called (the host shows its window with a progress bar) and the work goes on
    /// in slices that let the run loop draw.
    public func layOutWholeDocument(onNeedsIndicator: () -> Void = {}) async {
        computePlanNow()
        let clock = ContinuousClock()
        let began = clock.now
        var shown = false
        while layoutValidOffset < textStorage.length {
            isPreparing = true
            extendContiguousLayout(toY: .greatestFiniteMagnitude, orThroughOffset: nil, lineChunk: 20, budget: .milliseconds(4))
            isPreparing = false
            counters.catchUpSlices += 1
            let fraction = Double(layoutValidOffset) / Double(max(textStorage.length, 1))
            if !shown, LayoutProgressPolicy.shouldShowIndicator(
                elapsed: clock.now - began, fraction: fraction, threshold: LayoutProgressPolicy.openThreshold)
            {
                shown = true
                onNeedsIndicator()
            }
            if shown {
                onLayoutProgress?(fraction)
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        if shown { onLayoutProgress?(nil) }
        counters.openLayoutNanos = Self.nanos(clock.now - began)
    }

    func clipBoundsChanged() {
        syncTextViewWidth()
        refreshNoteViews()
        completionReposition()
        let clip = scrollView.contentView.bounds
        prepareLayout(forViewport: CGRect(x: clip.minX, y: clip.minY - textView.textContainerOrigin.y, width: clip.width, height: clip.height))
        // TextKit's own observer of the scroll ran first and laid the viewport out from an estimate:
        // lay it out again now that the frames are real.
        if layoutExtendedSinceSettle { settleViewport() }
    }

    /// Remembers where the in-order layout put the fragments at the top, in the middle and at the bottom of
    /// the visible rectangle, to see whether a viewport pass moves them.
    func recordProbes(visTop: CGFloat, visBottom: CGFloat) {
        let docStart = contentStorage.documentRange.location
        layoutProbes = []
        for t in [0.02, 0.5, 0.98] {
            let y = visTop + (visBottom - visTop) * t
            if let f = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: y)) {
                layoutProbes.append((contentStorage.offset(from: docStart, to: f.rangeInElement.location), f.layoutFragmentFrame.minY))
            }
        }
    }

    /// Where a fragment that starts at `offset` sits now, or nil when TextKit holds no laid-out fragment there (it drops
    /// the ones away from the viewport: what is left is an unplaced fragment with `state == .none` at y = 0).
    func laidOutFragmentY(at offset: Int) -> CGFloat? {
        let docStart = contentStorage.documentRange.location
        guard let loc = contentStorage.location(docStart, offsetBy: offset) else { return nil }
        var found: CGFloat?
        layoutManager.enumerateTextLayoutFragments(from: loc, options: []) { f in
            if contentStorage.offset(from: docStart, to: f.rangeInElement.location) == offset, f.state == .layoutAvailable { found = f.layoutFragmentFrame.minY }
            return false
        }
        return found
    }

    /// The frames of the chunk starts near the visible rectangle are still where the in-order layout put them. A fragment
    /// TextKit no longer holds is not a moved one: it is laid out again from its neighbours when it is needed.
    func checkpointsHold(visTop: CGFloat, visBottom: CGFloat) -> Bool {
        let height = visBottom - visTop
        for probe in layoutProbes {
            guard let y = laidOutFragmentY(at: probe.offset) else { continue }
            if abs(y - probe.y) > 0.5 { return false }
        }
        for cp in layoutCheckpoints where cp.y >= visTop - height && cp.y <= visBottom + height {
            guard let y = laidOutFragmentY(at: cp.offset) else { continue }
            if abs(y - cp.y) > 0.5 { return false }
        }
        return true
    }

    /// The fragments shown reach the end of the document: the viewport ends at the end of the text AND its last fragment sits
    /// where the in-order layout put the end of the text (a viewport that ends at the end of the text while the fragments stop
    /// short is a layout that was invalidated below, not the end). The end of the text is NOT the bottom of the last sheet: a
    /// last sheet that is only partly filled leaves padding below the last fragment, and a visible rectangle that reaches into
    /// it (the last page, the elastic bounce) has no more fragments to show.
    func reachesDocumentEnd(end: Int, bottom: CGFloat) -> Bool {
        guard end >= textStorage.length else { return false }
        if layoutValidOffset >= textStorage.length { return bottom >= layoutValidY - 1 }
        return bottom >= textView.frame.height - textView.textContainerOrigin.y - 300
    }

    /// The rectangle TextKit lays out for `bounds` (text container space). The blank part of a last sheet that is only partly
    /// filled can fill a small or magnified window: with no text in its viewport TextKit forgets where the fragments are and
    /// places them from an estimate on the way back up, which costs a layout of the whole document. The last lines stay in it.
    func viewportKeepingText(_ bounds: CGRect) -> CGRect {
        let lastRows = layoutValidY - metrics.em * 3
        guard !lex.lines.isEmpty, layoutValidOffset >= textStorage.length, lastRows > 0, bounds.minY > lastRows else { return bounds }
        return CGRect(x: bounds.minX, y: lastRows, width: bounds.width, height: bounds.maxY - lastRows)
    }

    /// What TextKit lays out for a viewport covers the visible rectangle, except that the sheet gap at its
    /// top (a blank paragraph that carries the spacing) is not a fragment it needs to show.
    func viewportCoversVisible(top: CGFloat, firstBottom: CGFloat, bottom: CGFloat, visTop: CGFloat, visBottom: CGFloat, atEnd: Bool) -> Bool {
        let topCovered = top <= max(visTop, 0) + 1
            || sheetGaps.gaps.contains { $0.top <= visTop + 1 + (metrics.em * 1.5) && $0.bottom + metrics.em * 1.5 >= top && top - visTop <= $0.bottom - $0.top + metrics.em * 3 }
        // (A viewport whose first fragment lies far above the visible rectangle has its anchor at an estimated position. Its
        // bottom counts, not its top: one that is taller than the window, a sheet's spacing, is where it belongs.)
        let sane = firstBottom >= visTop - (visBottom - visTop) * 2
        return topCovered && sane && (bottom >= visBottom - 1 || atEnd)
    }

    /// The first viewport pass after a jump anchors at an estimate even when the frames are real (it
    /// relocates, the next pass uses the corrected frames): pass until the fragments shown cover the
    /// visible rectangle (at most four passes).
    /// Called at the end of every viewport pass (`didLayout`); a pass that left the visible rectangle uncovered
    /// is repeated (not inside another settle).
    func settleAfterPass() {
        guard !isSettling, !isLoading, !lex.lines.isEmpty else { return }
        settleViewport(fromExplicit: false)
    }

    /// The text view got another width: the centred page (and the text column with it) moved. One viewport pass per
    /// turn of the run loop (a live resize or a sidebar drag sends one width per event), never from inside the frame
    /// change itself.
    func columnMoved() {
        guard !columnPassPending else { return }
        columnPassPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.columnPassPending = false
                self.textView.invalidateTextContainerOrigin()
                self.layoutViewportNow()
            }
        }
    }

    /// One viewport pass now (a width change moved the text column), settled like any pass.
    func layoutViewportNow() {
        guard !isLoading, !isSettling, !lex.lines.isEmpty else { return }
        settleViewport(fromExplicit: true)
    }

    func settleViewport(fromExplicit: Bool = true) {
        guard !isSettling else { return }
        isSettling = true
        defer { isSettling = false }
        layoutExtendedSinceSettle = false
        let controller = layoutManager.textViewportLayoutController
        let docStart = contentStorage.documentRange.location
        for pass in 0..<4 {
            if pass > 0 || fromExplicit { controller.layoutViewport() }
            guard let range = controller.viewportRange else { return }
            let clip = scrollView.contentView.bounds
            let visTop = clip.minY - textView.textContainerOrigin.y
            let visBottom = visTop + clip.height
            let end = contentStorage.offset(from: docStart, to: range.endLocation)
            var top = CGFloat.greatestFiniteMagnitude
            var firstBottom: CGFloat?
            var bottom: CGFloat = 0
            layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                if self.contentStorage.offset(from: docStart, to: f.rangeInElement.location) > end { return false }
                top = min(top, f.layoutFragmentFrame.minY)
                if firstBottom == nil { firstBottom = f.layoutFragmentFrame.maxY }
                bottom = max(bottom, f.layoutFragmentFrame.maxY)
                return true
            }
            let atEnd = reachesDocumentEnd(end: end, bottom: bottom)
            if viewportCoversVisible(top: top, firstBottom: firstBottom ?? 0, bottom: bottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd),
                checkpointsHold(visTop: visTop, visBottom: visBottom) || lastResettledTop == visTop
            { return }
            // (Once per scroll position: at the very end of the document the frames move with every pass.)
            if !checkpointsHold(visTop: visTop, visBottom: visBottom), lastResettledTop != visTop {
                lastResettledTop = visTop
                // The pass moved fragments that were laid out in order (it re-based them on its estimate):
                // lay the text down to here out in order again.
                layoutValidOffset = 0
                layoutValidY = 0
                layoutCheckpoints.removeAll(keepingCapacity: true)
                invalidateLayoutTail(from: 0)
                extendContiguousLayout(toY: visBottom + (visBottom - visTop) * 0.5, orThroughOffset: nil)
                recordProbes(visTop: visTop, visBottom: visBottom)
            }
            counters.viewportRepasses += 1
        }
        // Four passes did not cover the visible rectangle (TextKit anchored the viewport at an estimate far above
        // it, intermittently: depends on which background layout slice ran first). Last resort, rare: lay the whole
        // text down to the viewport out in order from the top, then ask for the viewport once more.
        let clip = scrollView.contentView.bounds
        let visTop = clip.minY - textView.textContainerOrigin.y
        layoutValidOffset = 0
        layoutValidY = 0
        layoutCheckpoints.removeAll(keepingCapacity: true)
        invalidateLayoutTail(from: 0)
        extendContiguousLayout(toY: visTop + clip.height * 2.5, orThroughOffset: nil)
        for _ in 0..<3 {
            controller.layoutViewport()
            counters.viewportRepasses += 1
            guard let range = controller.viewportRange else { return }
            let end = contentStorage.offset(from: docStart, to: range.endLocation)
            var top = CGFloat.greatestFiniteMagnitude
            var firstBottom: CGFloat?
            var bottom: CGFloat = 0
            layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                if self.contentStorage.offset(from: docStart, to: f.rangeInElement.location) > end { return false }
                top = min(top, f.layoutFragmentFrame.minY)
                if firstBottom == nil { firstBottom = f.layoutFragmentFrame.maxY }
                bottom = max(bottom, f.layoutFragmentFrame.maxY)
                return true
            }
            if viewportCoversVisible(top: top, firstBottom: firstBottom ?? 0, bottom: bottom, visTop: visTop, visBottom: visTop + clip.height, atEnd: reachesDocumentEnd(end: end, bottom: bottom)) { return }
        }
    }

    func extendContiguousLayout(
        toY bottom: CGFloat, orThroughOffset target: Int?, lineChunk: Int = 80, budget: Duration? = nil,
        progressThreshold: Duration? = nil
    ) {
        let clock = ContinuousClock()
        let began = clock.now
        var indicatorShown = false
        let startOffset = layoutValidOffset
        defer { if indicatorShown { onLayoutProgress?(nil) } }
        let length = textStorage.length
        let docStart = contentStorage.documentRange.location
        while layoutValidOffset < length, layoutValidY < bottom || (target.map { layoutValidOffset <= $0 } ?? false) {
            let startLine = lineIndex(containing: min(layoutValidOffset, lex.utf16Count))
            let start = lex.lines[startLine].from
            let endLine = min(startLine + lineChunk, lex.lines.count)
            let end = endLine >= lex.lines.count ? length : lex.lines[endLine].from
            guard end > start, let a = contentStorage.location(docStart, offsetBy: start),
                let b = contentStorage.location(docStart, offsetBy: end), let range = NSTextRange(location: a, end: b)
            else { return }
            layoutManager.ensureLayout(for: range)
            counters.layoutExtensions += 1
            layoutExtendedSinceSettle = true
            counters.layoutExtensionLines += endLine - startLine
            var maxY = layoutValidY
            if let last = contentStorage.location(docStart, offsetBy: end - 1),
                let f = layoutManager.textLayoutFragment(for: last)
            {
                maxY = f.layoutFragmentFrame.maxY
            }
            if let first = layoutManager.textLayoutFragment(for: a) {
                // Chunks abut: the first fragment of a chunk starts where the last of the one before ended.
                if layoutValidOffset > 0, abs(first.layoutFragmentFrame.minY - layoutValidY) > 1 { counters.layoutDiscontinuities += 1 }
                layoutCheckpoints.append((start, first.layoutFragmentFrame.minY))
            }
            layoutValidOffset = end
            layoutValidY = maxY
            if let budget, clock.now - began >= budget { return }
            if let threshold = progressThreshold, bottom.isFinite {
                let span = max(Double(length - startOffset), 1)
                let done = Double(layoutValidOffset - startOffset) / span
                let target = bottom.isFinite ? min(Double(layoutValidY) / Double(bottom), 1) : done
                let fraction = max(done, target) < 1 ? max(done, target) : 0.999
                if LayoutProgressPolicy.shouldShowIndicator(elapsed: clock.now - began, fraction: fraction, threshold: threshold) {
                    indicatorShown = true
                    onLayoutProgress?(fraction)
                }
            }
        }
    }

    /// Everything from `offset` down is laid out again when it is next needed: a fragment that exists there
    /// was placed from an estimate or under an older plan. One call for the whole tail (a chunk at a time
    /// costs much more when the document is laid out), the layout in order then only has to ensure.
    func invalidateLayoutTail(from offset: Int) {
        guard offset < textStorage.length else { return }
        let docStart = contentStorage.documentRange.location
        guard let a = contentStorage.location(docStart, offsetBy: offset),
            let range = NSTextRange(location: a, end: contentStorage.documentRange.endLocation)
        else { return }
        layoutManager.invalidateLayout(for: range)
        counters.tailInvalidations += 1
    }

    /// The contiguous valid layout now ends above `line` (its spacing or split state changed).
    func dropLayoutValidity(toLine line: Int) {
        let offset = lex.lines[min(line, lex.lines.count - 1)].from
        guard offset < layoutValidOffset else { return }
        var y: CGFloat = 0
        if let loc = contentStorage.location(contentStorage.documentRange.location, offsetBy: offset),
            let f = layoutManager.textLayoutFragment(for: loc)
        {
            y = f.layoutFragmentFrame.minY
        }
        layoutValidOffset = offset
        layoutValidY = y
        layoutCheckpoints.removeAll { $0.offset >= offset }
        layoutProbes.removeAll { $0.offset >= offset }
    }

    // MARK: Geometry

    func computeGaps() -> [SheetGaps.Gap] {
        let em = metrics.em
        let pages = plan.pageCount
        let count = ((pages + 1) + 15) / 16 * 16
        let lpp = CGFloat(metrics.linesPerPage)
        var out: [SheetGaps.Gap] = []
        for d in 0..<count {
            let more = d < pages && d < plan.endsWithMore.count && plan.endsWithMore[d]
            let contd = d + 1 < pages && d + 1 < plan.startsWithContinued.count && plan.startsWithContinued[d + 1]
            let top = metrics.containerContentTop(d) + (lpp - (more ? 1 : 0)) * em
            let bottom = metrics.containerContentTop(d + 1) + (contd ? em : 0)
            out.append(.init(top: top, bottom: bottom))
        }
        return out
    }

    func applyGaps() {
        let gaps = usesSheetGaps ? computeGaps() : []
        if gaps != appliedGaps {
            sheetGaps.gaps = gaps
            appliedGaps = gaps
            counters.exclusionResets += 1
        }
    }

    func applyGeometry() {
        guard let container = textView.textContainer else { return }
        let em = metrics.em
        container.size = NSSize(width: metrics.columnWidthEm * em, height: 10_000_000)
        applyGaps()
        var height = metrics.documentHeight(pages: plan.pageCount)
        if options.typewriter { height += scrollView.contentSize.height / 2 }
        textView.minSize = NSSize(width: 0, height: height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let width = wantedTextViewWidth
        if abs(textView.frame.height - height) > 0.5 || abs(textView.frame.width - width) > 0.5 {
            textView.setFrameSize(NSSize(width: width, height: height))
        }
    }

    /// The text view is as wide as the visible area (in its own, zoomed, coordinates) but not narrower than the sheet.
    var wantedTextViewWidth: CGFloat {
        let visible = scrollView.contentView.bounds.width
        let sheet = metrics.pageWidth + 32
        // Sideways scrolling exists only while the sheet does not fit (zoomed in, narrow window).
        let needsScroller = sheet > visible + 0.5
        if scrollView.hasHorizontalScroller != needsScroller { scrollView.hasHorizontalScroller = needsScroller }
        return needsScroller ? sheet : visible
    }

    /// The visible area changed width (the window, a sidebar, the zoom): the text view follows. The scroll view lays its
    /// clip out after the host's `layout`, so this is also asked when the clip's bounds change.
    func syncTextViewWidth() {
        guard !isSyncingWidth else { return }
        isSyncingWidth = true
        defer { isSyncingWidth = false }
        guard abs(textView.frame.width - wantedTextViewWidth) > 0.5 else { return }
        textView.setFrameSize(NSSize(width: wantedTextViewWidth, height: textView.frame.height))
    }

    /// Zoom of the desk: the scroll view magnifies the whole document view (sheets, text, notes), so the printed page
    /// and its pagination are untouched. The viewport is laid out again in the magnified coordinates.
    func applyZoom() {
        let z = ZoomSteps.nearest(options.zoom)
        guard abs(scrollView.magnification - z) > 0.0001 else { return }
        scrollView.magnification = z
        applyGeometry()
        layoutViewportNow()
        textView.needsDisplay = true
        refreshNoteViews()
    }

    // MARK: Paragraphs carried across a sheet gap

    /// A line of a paragraph that the page layout moved to the top of the next sheet.
    public struct CarriedLine: Sendable {
        /// UTF-16 range of the line's characters in the document.
        public var range: NSRange
        /// Container-space top of the line where it is drawn.
        public var drawnTop: CGFloat
        /// Index of the first line of the paragraph (0) .. this line, within the paragraph.
        public var lineInParagraph: Int
    }

    /// Every line that is drawn below a sheet gap although its paragraph started above it.
    public func carriedLines() -> [CarriedLine] {
        layoutManager.ensureLayout(for: contentStorage.documentRange)
        var out: [CarriedLine] = []
        let start = contentStorage.documentRange.location
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            guard let pf = f as? PagedFragment, f.textLineFragments.count > 1 else { return true }
            let shifts = pf.lineShifts()
            guard shifts.first == 0 else { return true }
            let base = contentStorage.offset(from: start, to: f.rangeInElement.location)
            for (i, line) in f.textLineFragments.enumerated() where shifts[i] > 0 && (i == 0 || shifts[i - 1] != shifts[i]) {
                // The line and the rest of the paragraph below it.
                let r = line.characterRange
                out.append(CarriedLine(
                    range: NSRange(location: base + r.location, length: r.length),
                    drawnTop: f.layoutFragmentFrame.minY + line.typographicBounds.minY + shifts[i], lineInParagraph: i))
            }
            return true
        }
        return out
    }

    // MARK: Hidden text and the caret

    /// True when anything is currently hidden (collapsed lines or hidden annotations).
    public var hasHiddenText: Bool {
        if collapsed.contains(true) { return true }
        for a in lex.annotations { if a.kind == .note ? true : !options.showBoneyard { return true } }
        return false
    }

    /// A caret position that is not inside hidden text. Inside a hidden stretch the caret moves
    /// to its far edge when moving forward, to its near edge otherwise; inside a group of hidden
    /// lines it moves to the start of the next visible line or the end of the previous one.
    func visibleLocation(_ location: Int, forward: Bool) -> Int {
        let lines = lex.lines
        let n = lines.count
        guard n > 0, collapsed.count == n else { return location }
        let loc = min(max(location, 0), lex.utf16Count)
        let j = lineIndex(containing: loc)
        if collapsed[j] {
            var a = j
            while a > 0, collapsed[a - 1] { a -= 1 }
            var b = j
            while b + 1 < n, collapsed[b + 1] { b += 1 }
            let end = b + 1 < n ? lines[b + 1].from : lex.utf16Count
            if forward { return end }
            return a > 0 ? lines[a - 1].to : end
        }
        for a in lex.annotations where (a.kind == .note ? true : !options.showBoneyard) {
            if a.range.from < loc && loc < a.range.to { return forward ? a.range.to : a.range.from }
            if a.range.from >= loc { break }
        }
        return loc
    }

    func adjustedSelection(_ range: NSRange, previous: NSRange) -> NSRange {
        guard hasHiddenText else { return range }
        if range.length == 0 {
            let forward = range.location >= previous.location
            return NSRange(location: visibleLocation(range.location, forward: forward), length: 0)
        }
        let start = visibleLocation(range.location, forward: false)
        let end = visibleLocation(NSMaxRange(range), forward: true)
        return NSRange(location: start, length: max(end - start, 0))
    }

    // MARK: Typewriter

    func caretRect() -> NSRect? { textRect(at: textView.selectedRange().location) }

    /// Where the line of `target` starts (view space), the text above it laid out first.
    func textRect(at target: Int) -> NSRect? {
        let offset = max(0, min(target, textStorage.length))
        guard let location = contentStorage.location(contentStorage.documentRange.location, offsetBy: offset)
        else { return nil }
        // The text above the caret is laid out in order first: a caret far from the laid-out part
        // would be positioned from an estimate.
        extendContiguousLayout(toY: -1, orThroughOffset: offset)
        _ = layoutManager.textLayoutFragment(for: location)
        var found: NSRect?
        layoutManager.enumerateTextSegments(
            in: NSTextRange(location: location), type: .standard, options: []
        ) { _, frame, _, _ in
            found = frame
            return false
        }
        guard let f = found else { return nil }
        let origin = textView.textContainerOrigin
        return f.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// Keeps the caret line at the vertical middle of the window.
    public func scrollCaretToTypewriterPosition() {
        // Jumping far away positions text from estimated heights; the real layout of the new
        // viewport moves the caret a little: correct until it sits where it should.
        for _ in 0..<4 {
            layoutManager.textViewportLayoutController.layoutViewport()
            guard let rect = caretRect() else { return }
            let clip = scrollView.contentView
            let target = rect.midY - clip.bounds.height * 0.5
            let maxY = max(textView.frame.height - clip.bounds.height, 0)
            let y = max(0, min(target, maxY))
            if abs(y - clip.bounds.origin.y) < 0.5 { return }
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// View-space y of the middle of the caret line, minus the scroll offset (for tests).
    public var caretYInWindowContent: CGFloat? {
        guard let rect = caretRect() else { return nil }
        return rect.midY - scrollView.contentView.bounds.origin.y
    }

    // MARK: Line bar actions (text edits through the text view: undoable)

    public var currentElement: BarElement? {
        LineBarModel.currentElement(lex, caret: min(textView.selectedRange().location, lex.utf16Count))
    }

    /// Applies an edit as ONE undo step.
    @discardableResult
    func perform(_ edit: LineBarEdit, actionName: String) -> Bool {
        let range = NSRange(location: edit.edit.range.lowerBound, length: edit.edit.range.count)
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        guard textView.shouldChangeText(in: range, replacementString: edit.edit.replacement) else { return false }
        textStorage.replaceCharacters(in: range, with: edit.edit.replacement)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: edit.caret, length: 0))
        undoManager.setActionName(actionName)
        return true
    }

    /// ⇥. Returns false when cycling does not apply (the view then inserts a tab).
    @discardableResult
    public func cycleElement(backwards: Bool = false) -> Bool {
        guard options.elementCycling, textView.selectedRange().length == 0 else { return false }
        guard let edit = LineBarModel.tabEdit(lex, caret: textView.selectedRange().location, backwards: backwards)
        else { return true }
        return perform(edit, actionName: "Change Element")
    }

    /// ↩. Returns false when the plain line break applies.
    @discardableResult
    public func openNextElement() -> Bool {
        guard options.elementCycling, textView.selectedRange().length == 0,
            let edit = LineBarModel.returnEdit(lex, caret: textView.selectedRange().location)
        else { return false }
        return perform(edit, actionName: "New Line")
    }

    /// A click on a line bar segment.
    @discardableResult
    public func setElement(_ element: BarElement) -> Bool {
        guard let edit = LineBarModel.setElementEdit(lex, caret: textView.selectedRange().location, element: element)
        else { return false }
        return perform(edit, actionName: "Change Element")
    }

    // MARK: Programmatic typing (tests, benchmark): the same path as the keyboard

    /// Inserts `string` at the caret through `NSTextView.insertText`, as ONE undo step.
    public func type(_ string: String) {
        undoManager.beginUndoGrouping()
        textView.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
        undoManager.endUndoGrouping()
    }

    public func setSelection(_ range: NSRange) { textView.setSelectedRange(range) }

    public enum FormatResult: Sendable, Equatable { case applied, emptySelection }

    /// B / I / U on the selection: ONE undo step, selection kept on the inner text.
    @discardableResult
    public func applyFormat(_ mark: InlineMark) -> FormatResult {
        let selection = textView.selectedRange()
        guard let edit = InlineFormatter.edit(mark, in: text, selection: selection) else { return .emptySelection }
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        // From the last change to the first: earlier ranges stay valid.
        for change in edit.changes.reversed() {
            guard textView.shouldChangeText(in: change.range, replacementString: change.replacement) else { continue }
            textStorage.replaceCharacters(in: change.range, with: change.replacement)
            textView.didChangeText()
        }
        textView.setSelectedRange(edit.selection)
        undoManager.setActionName(mark == .bold ? "Bold" : mark == .italic ? "Italic" : "Underline")
        return .applied
    }

    /// Marks lit for the current selection (Core's inline spans).
    public var activeMarks: Set<InlineMark> { InlineFormatter.active(in: lex, selection: textView.selectedRange()) }

    /// The first character of the selection, in the editor host's coordinates (origin top left): the selection bar's anchor.
    public func selectionAnchor() -> NSRect? {
        let r = textView.selectedRange()
        guard r.length > 0 else { return nil }
        var actual = NSRange()
        let screen = textView.firstRect(forCharacterRange: NSRange(location: r.location, length: 1), actualRange: &actual)
        guard let window = textView.window else { return nil }
        let inWindow = window.convertFromScreen(screen)
        // In the hosting view's coordinates with the origin at its TOP left (SwiftUI's).
        guard let host = scrollView.superview else { return nil }
        let rect = host.convert(inWindow, from: nil)
        return NSRect(x: rect.minX, y: host.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Puts the caret at `offset` and scrolls it to the middle of the window (navigator, palette).
    public func reveal(offset: Int) {
        let location = max(0, min(offset, textStorage.length))
        textView.setSelectedRange(NSRange(location: location, length: 0))
        scrollCaretToTypewriterPosition()
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: Save (explicit debug command only)

    /// Writes the current text to `url`. Never called implicitly.
    public func save(to url: URL) throws {
        try Data(encodedBytes()).write(to: url, options: .atomic)
    }
}


/// When a layout that runs in the foreground gets a progress indicator (D21): when the whole job is
/// predicted, from what has been done so far, to take longer than the threshold.
public enum LayoutProgressPolicy {
    public static let openThreshold: Duration = .milliseconds(150)
    public static let jumpThreshold: Duration = .milliseconds(100)
    /// Work shorter than this is never worth an indicator, and a prediction from less is noise.
    public static let minimumElapsed: Duration = .milliseconds(15)

    public static func shouldShowIndicator(elapsed: Duration, fraction: Double, threshold: Duration) -> Bool {
        guard fraction > 0, fraction < 1, elapsed >= minimumElapsed else { return false }
        return seconds(elapsed) / fraction > seconds(threshold)
    }

    static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
