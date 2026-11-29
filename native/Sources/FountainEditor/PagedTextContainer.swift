import AppKit

/// Gaps between sheets in container coordinates: `[top, bottom)` intervals, ascending, disjoint.
/// Shared by reference with every `PagedFragment` (the controller replaces `gaps` after a plan).
final class SheetGaps: @unchecked Sendable {
    struct Gap: Equatable {
        var top: CGFloat
        var bottom: CGFloat
    }
    var gaps: [Gap] = [] { didSet { version &+= 1 } }
    private(set) var version = 0

    /// Container points: far below a line (14.5 pt) and above the drift of hidden lines.
    static let tolerance: CGFloat = 0.5

    /// The gap that the line `[minY, maxY)` overlaps, if any.
    func overlapping(minY: CGFloat, maxY: CGFloat) -> Gap? {
        var lo = 0
        var hi = gaps.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if gaps[mid].top < maxY { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let g = gaps[lo - 1]
        // A line whose edge is within `tolerance` of the gap does not overlap it: collapsed (hidden)
        // lines have a height of 0.01 pt and lines above accumulate that drift.
        return minY < g.bottom - Self.tolerance && maxY > g.top + Self.tolerance ? g : nil
    }
}

/// Layout fragment that carries the lines of a paragraph across the gap between two sheets.
///
/// The container stays a plain rectangle (any exclusion path or non-rectangular container makes
/// TextKit 2's per-keystroke cost grow with the caret's distance from the document start, measured
/// 2 ms at the top, 18 ms in the middle and 101 ms at the end of 120 pages). The fragment lays its
/// lines out normally and draws each line below the gap it would have crossed. It does NOT report a
/// taller frame (TextKit ignores it for the paragraphs below in some layout paths): the plan adds the
/// gap as paragraph spacing after the paragraph, which TextKit positions everything below from.
final class PagedFragment: NSTextLayoutFragment {
    var sheetGaps: SheetGaps?
    private var cache: (y: CGFloat, height: CGFloat, version: Int, count: Int, shifts: [CGFloat])?

    /// The paragraph holds nothing but white space (a blank source line).
    private var isBlankParagraph: Bool {
        // From the laid-out line (a snapshot): the element's own string is fetched lazily from the
        // storage and may be mid-edit.
        let lines = super.textLineFragments
        guard lines.count == 1, let line = lines.first else { return false }
        let text = line.attributedString.string as NSString
        let r = line.characterRange
        guard r.location >= 0, NSMaxRange(r) <= text.length else { return false }
        return text.substring(with: r).allSatisfy { $0.isWhitespace || $0.isNewline }
    }

    /// Extra offset (down) of each line fragment of this fragment, relative to where the layout put
    /// it: a line that would overlap a gap moves to the top of the next sheet. Only paragraphs that the
    /// paginator splits across two sheets have such lines: everything else is moved by real paragraph
    /// spacing (`PagePlan.lineSpacing`), which TextKit positions the rest of the document from. The
    /// spacing after a split paragraph equals the gap, so the paragraphs below start where it ends.
    /// Blank lines are never moved (nothing to see).
    func lineShifts() -> [CGFloat] {
        let base = super.layoutFragmentFrame
        let lines = super.textLineFragments
        guard let sheetGaps, !sheetGaps.gaps.isEmpty, !isBlankParagraph else {
            return [CGFloat](repeating: 0, count: lines.count)
        }
        if let c = cache, c.y == base.minY, c.height == base.height, c.version == sheetGaps.version, c.count == lines.count {
            return c.shifts
        }
        var shifts = [CGFloat](repeating: 0, count: lines.count)
        defer { cache = (base.minY, base.height, sheetGaps.version, lines.count, shifts) }
        var shift: CGFloat = 0
        for (i, line) in lines.enumerated() {
            let b = line.typographicBounds
            let top = base.minY + b.minY + shift
            if let g = sheetGaps.overlapping(minY: top, maxY: top + b.height) { shift += g.bottom - top }
            shifts[i] = shift
        }
        return shifts
    }

    /// Inverse of `shift(atUnshiftedY:)` for hit testing: a container-space y that is where a
    /// carried line is DRAWN, mapped back to where TextKit laid the line out.
    func unshifted(drawnY y: CGFloat) -> CGFloat {
        let shifts = lineShifts()
        guard shifts.contains(where: { $0 != 0 }) else { return y }
        let base = super.layoutFragmentFrame
        for (i, line) in super.textLineFragments.enumerated() {
            let b = line.typographicBounds
            let top = base.minY + b.minY + shifts[i]
            if y >= top, y < top + b.height { return y - shifts[i] }
        }
        return y
    }

    /// The shift of the line whose (unshifted, container-space) vertical extent holds `y`.
    func shift(atUnshiftedY y: CGFloat) -> CGFloat {
        let shifts = lineShifts()
        guard shifts.contains(where: { $0 != 0 }) else { return 0 }
        let base = super.layoutFragmentFrame
        for (i, line) in super.textLineFragments.enumerated() {
            let b = line.typographicBounds
            if y >= base.minY + b.minY - 0.01, y < base.minY + b.maxY + 0.01 { return shifts[i] }
        }
        return shifts.last ?? 0
    }

    override var renderingSurfaceBounds: CGRect {
        var r = super.renderingSurfaceBounds
        if let last = lineShifts().last, last > 0 { r.size.height += last }
        return r
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        let shifts = lineShifts()
        for (i, line) in super.textLineFragments.enumerated() {
            // `draw(at:in:)` takes the line fragment's origin (top-left of its typographic bounds)
            // in the fragment's coordinate space, as `NSTextLayoutFragment.draw` passes it.
            let o = line.typographicBounds.origin
            line.draw(at: CGPoint(x: point.x + o.x, y: point.y + shifts[i] + o.y), in: context)
        }
    }
}


/// Text layout manager that reports text segments (caret, selection highlight) where the fragments
/// DRAW the lines, i.e. below the sheet gap for the lines a `PagedFragment` carried across it.
final class PagedLayoutManager: NSTextLayoutManager {
    override func enumerateTextSegments(
        in textRange: NSTextRange, type: NSTextLayoutManager.SegmentType, options: NSTextLayoutManager.SegmentOptions = [],
        using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool
    ) {
        // AppKit's own caret and selection drawing ask with `.rangeNotRequired`, which leaves `range`
        // nil; the shift needs the range to find the fragment, so the option is not passed on.
        var needed = options
        needed.remove(.rangeNotRequired)
        super.enumerateTextSegments(in: textRange, type: type, options: needed) { range, frame, baseline, container in
            var f = frame
            // (A lookup by point would estimate layout positions from the document start.)
            if let range, let fragment = self.textLayoutFragment(for: range.location) as? PagedFragment {
                f.origin.y += fragment.shift(atUnshiftedY: frame.midY)
            }
            let b = baseline
            return block(range, f, b, container)
        }
    }
}
