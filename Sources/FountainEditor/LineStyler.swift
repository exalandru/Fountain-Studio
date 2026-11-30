import AppKit
import FountainCore

/// Everything that decides how one source line looks. Attributes only, never characters (I2).
struct LineStyleInput {
    var line: LexedLine
    /// The paragraph is invisible: collapsed to (almost) no height.
    var collapsed: Bool
    /// Absolute UTF-16 ranges inside the line that are hidden annotations.
    var hiddenRanges: [NSRange]
    /// Visible annotations (coloured): notes and boneyard.
    var noteRanges: [NSRange]
    var boneyardRanges: [NSRange]
    var spacingAfterEm: Double
    var dim: Bool
    /// Display-only element for the line (the cue the caret line below will make it); nil: the lexed kind.
    var displayKind: LineKind? = nil
}

/// Builds attribute dictionaries. One instance per (options, metrics); cheap to recreate.
@MainActor
final class LineStyler {
    let options: EditorOptions
    let metrics: EditorMetrics
    let palette: PaperPalette
    private var paragraphCache: [ParagraphKey: NSParagraphStyle] = [:]
    private var fontCache: [FontKey: NSFont] = [:]
    private let tinyFont: NSFont

    private struct ParagraphKey: Hashable {
        var kind: LineKind
        var collapsed: Bool
        var spacing: Double
    }
    private struct FontKey: Hashable {
        var bold: Bool
        var italic: Bool
    }

    init(options: EditorOptions, metrics: EditorMetrics) {
        self.options = options
        self.metrics = metrics
        self.palette = PaperPalette.palette(options.paper)
        self.tinyFont = EditorFonts.font(size: 0.1, bold: false, italic: false)
    }

    func font(bold: Bool, italic: Bool) -> NSFont {
        let key = FontKey(bold: bold, italic: italic)
        if let f = fontCache[key] { return f }
        let f = EditorFonts.font(size: metrics.em, bold: bold, italic: italic)
        fontCache[key] = f
        return f
    }

    func paragraphStyle(kind: LineKind, collapsed: Bool, spacingEm: Double) -> NSParagraphStyle {
        let key = ParagraphKey(kind: kind, collapsed: collapsed, spacing: spacingEm)
        if let p = paragraphCache[key] { return p }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = 0
        style.paragraphSpacing = 0
        if collapsed {
            style.minimumLineHeight = 0.01
            style.maximumLineHeight = 0.01
            style.paragraphSpacing = CGFloat(spacingEm) * metrics.em
        } else {
            style.minimumLineHeight = metrics.em
            style.maximumLineHeight = metrics.em
            style.paragraphSpacing = CGFloat(spacingEm) * metrics.em
            let column = ElementColumn.of(kind)
            style.alignment = column.alignment
            // A tab is one Courier cell wide (0.6 em), as the paginator counts it: TextKit's default tab
            // interval would make a line with tabs wrap differently from the paginator's count.
            style.tabStops = []
            style.defaultTabInterval = 0.6 * metrics.em
            style.firstLineHeadIndent = column.leftEm * metrics.em
            style.headIndent = column.leftEm * metrics.em
            style.tailIndent = -(metrics.columnWidthEm - column.leftEm - column.widthEm) * metrics.em
        }
        paragraphCache[key] = style
        return style
    }

    private func color(_ c: NSColor, dim: Bool) -> NSColor {
        dim ? c.withAlphaComponent(c.alphaComponent * 0.28) : c
    }

    /// Attributes of the whole paragraph.
    func base(_ input: LineStyleInput) -> [NSAttributedString.Key: Any] {
        let kind = input.displayKind ?? input.line.kind
        let bold = kind == .sceneHeading && options.formatted
        var italic = false
        var ink = palette.ink.nsColor
        switch kind {
        case .section: ink = palette.faint.nsColor
        case .synopsis:
            ink = palette.faint.nsColor
            italic = true
        case .pageBreak: ink = palette.faint.nsColor
        case .note: ink = DeskTokens.warn.nsColor.withAlphaComponent(0.8)
        case .boneyard: ink = palette.faint.nsColor
        default: break
        }
        let f = input.collapsed ? tinyFont : font(bold: bold, italic: italic)
        return [
            .font: f,
            .foregroundColor: input.collapsed ? NSColor.clear : color(ink, dim: input.dim),
            .paragraphStyle: paragraphStyle(
                kind: kind, collapsed: input.collapsed, spacingEm: input.spacingAfterEm),
        ]
    }

    /// Runs on top of the paragraph attributes: emphasis, hidden syntax, annotations.
    func runs(_ input: LineStyleInput) -> [(NSRange, [NSAttributedString.Key: Any])] {
        if input.collapsed { return [] }
        var out: [(NSRange, [NSAttributedString.Key: Any])] = []
        let line = input.line
        let hide: [NSAttributedString.Key: Any] = [.font: tinyFont, .foregroundColor: NSColor.clear]

        for r in input.noteRanges {
            out.append(
                (
                    r,
                    [
                        .font: font(bold: false, italic: true),
                        .foregroundColor: color(DeskTokens.warn.nsColor.withAlphaComponent(0.8), dim: input.dim),
                    ]
                ))
        }
        for r in input.boneyardRanges {
            out.append((r, [.foregroundColor: color(palette.faint.nsColor, dim: input.dim)]))
        }

        // Inline emphasis on the lexer's useful text.
        let rawNS = line.raw as NSString
        if !line.text.isEmpty, line.kind != .empty {
            let at = rawNS.range(of: line.text)
            let offset = line.from + (at.location == NSNotFound ? 0 : at.location)
            if line.text.contains(where: { "*_".contains($0) || $0 == "\\" }) {
                let spans = parseInline(line.text, offset: offset)
                let sceneBold = line.kind == .sceneHeading && options.formatted
                for span in spans where span.bold || span.italic || span.underline {
                    guard span.to > span.from else { continue }
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: font(bold: span.bold || sceneBold, italic: span.italic)
                    ]
                    if span.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                    out.append((NSRange(location: span.from, length: span.to - span.from), attrs))
                }
                if options.formatted {
                    for m in inlineMarkerRanges(line.text, offset: offset) where m.to > m.from {
                        out.append((NSRange(location: m.from, length: m.to - m.from), hide))
                    }
                }
            }
        }

        // Forcing syntax (`.` `!` `@` `>` `~`, `#` sections, `=` synopses, `#1#` numbers).
        if options.formatted, line.kind != .empty {
            let raw = line.raw
            let units = Array(raw.utf16)
            var lead = 0
            while lead < units.count, units[lead] == 0x20 || units[lead] == 0x09 { lead += 1 }
            if lead < units.count {
                switch line.kind {
                case .section:
                    out.append((NSRange(location: line.from + lead, length: min(line.depth ?? 1, units.count - lead)), hide))
                case .synopsis:
                    out.append((NSRange(location: line.from + lead, length: 1), hide))
                case .centered:
                    // `> TEXT <`: both arrows are syntax.
                    out.append((NSRange(location: line.from + lead, length: 1), hide))
                    var end = units.count
                    while end > lead, units[end - 1] == 0x20 || units[end - 1] == 0x09 { end -= 1 }
                    if end - 1 > lead, units[end - 1] == 0x3C {
                        out.append((NSRange(location: line.from + end - 1, length: 1), hide))
                    }
                default:
                    if line.forced, line.kind != .dialogue {
                        out.append((NSRange(location: line.from + lead, length: 1), hide))
                    }
                }
            }
            if line.kind == .sceneHeading, line.sceneNumber != nil, let range = sceneNumberRange(units) {
                out.append((NSRange(location: line.from + range.location, length: range.length), hide))
            }
        }

        // Print fix A: the dual-dialogue `^` ending a cue is syntax. Hidden like the other markup when formatted (the
        // sheet then shows the cue as it prints), muted otherwise. Attributes only.
        if (input.displayKind ?? line.kind) == .character, let range = dualMarkerRange(Array(line.raw.utf16)) {
            let r = NSRange(location: line.from + range.location, length: range.length)
            out.append((r, options.formatted ? hide : [.foregroundColor: color(palette.faint.nsColor, dim: input.dim)]))
        }

        // Hidden annotations last: they win over everything else.
        for r in input.hiddenRanges { out.append((r, hide)) }
        return out
    }

    /// ` ^` at the end of a character cue (the space before it included), as a UTF-16 range inside the raw line.
    private func dualMarkerRange(_ u: [UInt16]) -> NSRange? {
        var end = u.count
        while end > 0, u[end - 1] == 0x20 || u[end - 1] == 0x09 { end -= 1 }
        guard end > 1, u[end - 1] == 0x5E else { return nil }
        var start = end - 1
        while start > 0, u[start - 1] == 0x20 || u[start - 1] == 0x09 { start -= 1 }
        // A cue made of the marker alone has no name to keep.
        guard start > 0 else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// ` #12A#` at the end of a heading, as UTF-16 range inside the raw line.
    private func sceneNumberRange(_ u: [UInt16]) -> NSRange? {
        var end = u.count
        while end > 0, u[end - 1] == 0x20 || u[end - 1] == 0x09 { end -= 1 }
        guard end > 0, u[end - 1] == 0x23 else { return nil }
        var k = end - 2
        while k >= 0, u[k] != 0x23 { k -= 1 }
        guard k >= 0 else { return nil }
        var start = k
        while start > 0, u[start - 1] == 0x20 { start -= 1 }
        return NSRange(location: start, length: end - start)
    }
}
