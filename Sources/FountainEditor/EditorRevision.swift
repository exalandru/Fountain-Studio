import AppKit
import FountainCore

/// A production revision as the editor shows it (mockup state `rev`): the locked draft the text is compared with, the
/// colour being worked on and the header printed on every sheet. Nothing of it is ever written into the text (I2).
public struct EditorRevision: Equatable, Sendable {
    public var baseline: String
    public var colour: RevisionColour
    /// The composed header, e.g. `BLUE REVISION - 29/11/26`.
    public var header: String

    public init(baseline: String, colour: RevisionColour, header: String) {
        self.baseline = baseline
        self.colour = colour
        self.header = header
    }
}

extension FountainEditorController {
    func revisionChanged() {
        revisionTask?.cancel()
        revisionGeneration += 1
        if revision == nil {
            revisedLines = []
            textView.needsDisplay = true
            onRevisionMarksChanged?()
        } else {
            scheduleRevisionMarks(immediately: true)
        }
    }

    /// Recomputes `revisedLines` off the main actor, 350 ms after the last edit (a diff of the whole script is not a
    /// per-keystroke cost). The marks of the previous result stay until the new one arrives.
    func scheduleRevisionMarks(immediately: Bool = false) {
        guard let revision else { return }
        revisionGeneration += 1
        let mine = revisionGeneration
        revisionTask?.cancel()
        revisionTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(350)) }
            if Task.isCancelled { return }
            guard let self, self.revisionGeneration == mine else { return }
            let current = self.text
            let baseline = revision.baseline
            let lines = await Task.detached(priority: .utility) { FountainCore.revisedLines(baseline: baseline, current: current) }.value
            guard self.revisionGeneration == mine, !Task.isCancelled else { return }
            self.revisedLines = Set(lines.map { $0 - 1 })
            self.textView.needsDisplay = true
            self.onRevisionMarksChanged?()
        }
    }

    /// Synchronous recomputation (tests, capture).
    public func updateRevisionMarksNow() {
        guard let revision else { revisedLines = []; return }
        revisedLines = Set(FountainCore.revisedLines(baseline: revision.baseline, current: text).map { $0 - 1 })
        textView.needsDisplay = true
        onRevisionMarksChanged?()
    }

    /// The colour of the marks and the header: the revision's strong tint (display only), the paper's ink for white.
    func revisionInk(_ palette: PaperPalette) -> NSColor {
        guard let revision, let hex = revisionInkHex(revision.colour), hex.count == 7, let v = UInt32(hex.dropFirst(), radix: 16) else {
            return palette.ink.nsColor
        }
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// `*` in the right margin beside each changed line, in the revision colour.
    func drawRevisionMarks(frames: ViewportFrames, contentLeft: CGFloat, palette: PaperPalette) {
        guard revision != nil, !revisedLines.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: EditorFonts.font(size: metrics.em, bold: true, italic: false), .foregroundColor: revisionInk(palette),
        ]
        let x = contentLeft + (metrics.columnWidthEm + 0.7) * metrics.em
        for line in revisedLines {
            guard let f = frames.byLine[line], line < lex.lines.count, !collapsed[line] else { continue }
            ("*" as NSString).draw(at: NSPoint(x: x, y: f.minY), withAttributes: attrs)
        }
    }

    /// The revision header on a sheet, left of the page label (the PDF's header: 3 em from the top, 6 em from the left).
    func drawRevisionHeader(on sheet: NSRect, palette: PaperPalette) {
        guard let revision, !revision.header.isEmpty else { return }
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = metrics.em
        p.maximumLineHeight = metrics.em
        p.lineBreakMode = .byClipping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: EditorFonts.font(size: metrics.em, bold: true, italic: false), .foregroundColor: revisionInk(palette),
            .paragraphStyle: p,
        ]
        (revision.header as NSString).draw(
            in: NSRect(x: sheet.minX + 6 * metrics.em, y: sheet.minY + 3 * metrics.em, width: sheet.width - 18 * metrics.em, height: metrics.em * 1.2),
            withAttributes: attrs)
    }
}
