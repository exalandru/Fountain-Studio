import AppKit
import FountainCore

// Read aloud, the editor's part: the passage being heard is DRAWN under the text, as the sheets and the gutter bar are,
// and the page follows it. Nothing here touches the text storage, the undo stack or the selection (R4).

/// What to light: the lines of `range`; with `speech`, the whole block they belong to (cue, parentheticals, lines).
public struct ReadingMark: Equatable, Sendable {
    public var range: NSRange
    public var speech: Bool
    public init(range: NSRange, speech: Bool) {
        self.range = range
        self.speech = speech
    }
}

extension FountainEditorController {
    /// The source lines the mark lights; nil when its range is not of this text.
    public var readingLines: ClosedRange<Int>? {
        guard let mark = readingMark, !lex.lines.isEmpty, mark.range.location >= 0, NSMaxRange(mark.range) <= lex.utf16Count else { return nil }
        var first = lineIndex(containing: mark.range.location)
        var last = lineIndex(containing: max(mark.range.location, NSMaxRange(mark.range) - 1))
        if mark.speech {
            while first > 0, lex.lines[first - 1].kind != .empty { first -= 1 }
            while last + 1 < lex.lines.count, lex.lines[last + 1].kind != .empty { last += 1 }
        }
        return first...max(first, last)
    }

    /// The lit rectangles (text view space), one per sheet, of the lines that are laid out in the viewport.
    public var readingMarkRects: [NSRect] {
        guard let lines = readingLines, let viewport = layoutManager.textViewportLayoutController.viewportRange else { return [] }
        let m = metrics
        let origin = textView.textContainerOrigin
        let docStart = contentStorage.documentRange.location
        let from = lex.lines[lines.lowerBound].from
        let to = lex.lines[lines.upperBound].to
        let start = contentStorage.offset(from: docStart, to: viewport.location)
        let end = contentStorage.offset(from: docStart, to: viewport.endLocation)
        guard to >= start, from <= end else { return [] }
        var bySheet: [Int: (top: CGFloat, bottom: CGFloat)] = [:]
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let offset = self.contentStorage.offset(from: docStart, to: fragment.rangeInElement.location)
            if offset > end || offset > to { return false }
            let line = self.lineIndex(containing: offset)
            guard lines.contains(line), line >= self.collapsed.count || !self.collapsed[line] else { return true }
            let frame = fragment.layoutFragmentFrame
            let shifts = (fragment as? PagedFragment)?.lineShifts() ?? []
            for (i, text) in fragment.textLineFragments.enumerated() {
                let shift = i < shifts.count ? shifts[i] : 0
                let top = frame.minY + text.typographicBounds.minY + shift + origin.y
                let bottom = top + text.typographicBounds.height
                let sheet = max(0, Int((top - m.deskTop) / m.stride))
                let old = bySheet[sheet] ?? (top, bottom)
                bySheet[sheet] = (min(old.top, top), max(old.bottom, bottom))
            }
            return true
        }
        guard let mark = readingMark else { return [] }
        let contentLeft = pageLeft(width: textView.bounds.width) + m.leftMarginEm * m.em
        // `.ra-hl`: a speech sits on the dialogue column, anything else on the full one; 7 above, 5 below (14.5 pt em).
        let x = contentLeft + (mark.speech ? 5 * m.em : -m.em)
        let width = mark.speech ? 23.5 * m.em : (m.columnWidthEm + 1.5) * m.em
        let unit = m.em / 14.5
        return bySheet.sorted { $0.key < $1.key }.map { _, v in
            NSRect(x: x, y: v.top - 7 * unit, width: width, height: v.bottom - v.top + 12 * unit)
        }
    }

    func drawReadingMark(context: CGContext, dirty: NSRect) {
        for rect in readingMarkRects where rect.intersects(dirty) {
            context.saveGState()
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            DeskTokens.accent.nsColor.withAlphaComponent(0.16).setFill()
            path.fill()
            path.addClip()
            DeskTokens.accent.nsColor.setFill()
            NSRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height).fill()
            context.restoreGState()
        }
    }

    /// Follows the reading: the lit passage goes a third of the way down the window. `animated` only for a short move.
    public func scrollToReadingMark(animated: Bool) {
        guard let lines = readingLines else { return }
        let offset = lex.lines[lines.lowerBound].from
        let clip = scrollView.contentView
        // As for the typewriter position: a far jump is placed from estimates first, so correct until it sits.
        for pass in 0..<4 {
            layoutViewportNow()
            guard let rect = textRect(at: offset) else { return }
            let target = max(0, min(rect.minY - clip.bounds.height / 3, textView.frame.height - clip.bounds.height))
            let distance = abs(target - clip.bounds.origin.y)
            if distance < 0.5 { break }
            let point = NSPoint(x: clip.bounds.origin.x, y: target)
            if pass == 0, animated, distance < clip.bounds.height {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.25
                    clip.animator().setBoundsOrigin(point)
                }
                scrollView.reflectScrolledClipView(clip)
                break
            }
            clip.setBoundsOrigin(point)
            scrollView.reflectScrolledClipView(clip)
        }
        textView.needsDisplay = true
    }
}
