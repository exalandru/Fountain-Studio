import FountainCore
import Foundation

/// B / I / U: the Fountain marks `**`, `*` and `_` around the selection (the formatting of `formatSelection` in
/// `useEditorChrome.ts`). Pure: text and selection in, edits and the new selection out.
public enum InlineMark: Sendable, CaseIterable {
    case bold, italic, underline

    public var marker: String {
        switch self {
        case .bold: return "**"
        case .italic: return "*"
        case .underline: return "_"
        }
    }
}

public struct FormatChange: Sendable, Equatable {
    public var range: NSRange
    public var replacement: String
}

public struct FormatEdit: Sendable, Equatable {
    /// In ORIGINAL coordinates, ascending, not overlapping.
    public var changes: [FormatChange]
    /// The selection after the edit (the inner text, as Electron keeps it).
    public var selection: NSRange
}

public enum InlineFormatter {
    /// nil for an empty selection (the caller says "select text first") or one made only of marks and spaces.
    /// Removes the mark when it already surrounds the text, adds it otherwise.
    ///
    /// The marks are hidden in the editor, so the user cannot see whether a selection includes them: the
    /// selection is first narrowed to its text (marker characters and spaces at its edges are left out), and the
    /// marks around that text are read as one block of `*` and `_` on each side. So `**word**` selected whole, or
    /// with only some of its stars, still toggles bold instead of wrapping the marks again (`*****word*****`), and
    /// bold on `_word_` inside `***…***` finds the stars beyond the underscore. A selection over several lines is
    /// formatted line by line (Fountain emphasis does not cross a line); the mark is removed only when every line
    /// has it.
    ///
    /// Differences from the Electron code, on purpose: the run of marker characters is counted, so `**x**` +
    /// italic gives `***x***` (Electron removed one star on each side, turning bold into italic); the narrowing and
    /// the per-line rule above (Electron wrapped the marks again, or across lines).
    public static func edit(_ mark: InlineMark, in text: String, selection: NSRange) -> FormatEdit? {
        guard selection.length > 0 else { return nil }
        let ns = text as NSString
        var segments: [NSRange] = []
        var lineStart = selection.location
        let end = NSMaxRange(selection)
        while lineStart <= end {
            var lineEnd = lineStart
            while lineEnd < end, !isNewline(ns.character(at: lineEnd)) { lineEnd += 1 }
            if let t = trimmed(ns, NSRange(location: lineStart, length: lineEnd - lineStart)) { segments.append(t) }
            if lineEnd >= end { break }
            lineStart = lineEnd + 1
        }
        guard !segments.isEmpty else { return nil }
        let plans = segments.map { plan(mark, ns, $0) }
        let remove = plans.allSatisfy(\.present)
        var changes: [FormatChange] = []
        for p in plans where p.present == remove { changes += remove ? p.removal : p.addition }
        changes.sort { $0.range.location < $1.range.location }
        let first = segments[0].location, last = NSMaxRange(segments[segments.count - 1])
        return FormatEdit(changes: changes, selection: NSRange(location: shifted(first, changes, insertAtIsBefore: true),
            length: shifted(last, changes, insertAtIsBefore: false) - shifted(first, changes, insertAtIsBefore: true)))
    }

    private struct Plan { var present: Bool; var removal: [FormatChange]; var addition: [FormatChange] }

    private static func plan(_ mark: InlineMark, _ ns: NSString, _ r: NSRange) -> Plan {
        let s = r.location, e = NSMaxRange(r)
        var ls = s
        while ls > 0, isMarker(ns.character(at: ls - 1)) { ls -= 1 }
        var re = e
        while re < ns.length, isMarker(ns.character(at: re)) { re += 1 }
        let m = mark.marker, n = m.utf16.count
        // Adding the mark over text that already holds it inside would nest it (`**Un **x** y**`: no parser reads that
        // as bold and the stars stay visible), so the same mark inside the text is dropped first.
        let addAtText = innerRemovals(mark, ns, NSRange(location: s, length: e - s))
            + [FormatChange(range: NSRange(location: s, length: 0), replacement: m),
               FormatChange(range: NSRange(location: e, length: 0), replacement: m)]
        switch mark {
        case .underline:
            let left = (ls..<s).last { ns.character(at: $0) == underscore }
            let right = (e..<re).first { ns.character(at: $0) == underscore }
            if let left, let right {
                return Plan(present: true,
                    removal: [FormatChange(range: NSRange(location: left, length: 1), replacement: ""),
                              FormatChange(range: NSRange(location: right, length: 1), replacement: "")],
                    addition: [])
            }
            return Plan(present: false, removal: [], addition: addAtText)
        case .bold, .italic:
            // The star run nearest the text on each side, inside the block of marks.
            let leftRun = starRun(ns, in: ls..<s, nearestEnd: true)
            let rightRun = starRun(ns, in: e..<re, nearestEnd: false)
            let k = min(leftRun?.count ?? 0, rightRun?.count ?? 0)
            if let leftRun, let rightRun, isPresent(mark, run: k) {
                return Plan(present: true,
                    removal: [FormatChange(range: NSRange(location: leftRun.upperBound - n, length: n), replacement: ""),
                              FormatChange(range: NSRange(location: rightRun.lowerBound, length: n), replacement: "")],
                    addition: [])
            }
            if let leftRun, let rightRun, k > 0 {
                // Join the existing run (italic + bold = `***`), on its inner side.
                return Plan(present: false, removal: [], addition: [
                    FormatChange(range: NSRange(location: leftRun.upperBound, length: 0), replacement: m),
                    FormatChange(range: NSRange(location: rightRun.lowerBound, length: 0), replacement: m)])
            }
            return Plan(present: false, removal: [], addition: addAtText)
        }
    }

    /// The delimiters of `mark` strictly inside `r` (found by Core's inline parse of the line), as deletions: both
    /// stars of a bold run, one of an italic one (`***` keeps the other mark), the underscores of an underline.
    private static func innerRemovals(_ mark: InlineMark, _ ns: NSString, _ r: NSRange) -> [FormatChange] {
        let line = ns.lineRange(for: r)
        var content = line
        while content.length > 0, isNewline(ns.character(at: NSMaxRange(content) - 1)) { content.length -= 1 }
        let lineText = ns.substring(with: content)
        var out: [FormatChange] = []
        for marker in inlineMarkerRanges(lineText, offset: content.location) {
            let lo = max(marker.from, r.location), hi = min(marker.to, NSMaxRange(r))
            guard lo < hi else { continue }
            var i = lo
            while i < hi {
                let c = ns.character(at: i)
                var j = i
                while j < hi, ns.character(at: j) == c { j += 1 }
                let run = j - i
                switch (mark, c) {
                case (.underline, underscore): out.append(FormatChange(range: NSRange(location: i, length: run), replacement: ""))
                case (.bold, star) where run >= 2: out.append(FormatChange(range: NSRange(location: i, length: 2), replacement: ""))
                case (.italic, star) where run == 1 || run == 3: out.append(FormatChange(range: NSRange(location: i, length: 1), replacement: ""))
                default: break
                }
                i = j
            }
        }
        return out
    }

    private static let star = unichar(UInt8(ascii: "*")), underscore = unichar(UInt8(ascii: "_"))
    private static func isMarker(_ c: unichar) -> Bool { c == star || c == underscore }
    private static func isNewline(_ c: unichar) -> Bool { c == 10 || c == 13 }
    private static func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 || c == 0xA0 }

    /// The text of a line segment without the marks and spaces at its edges (nil when nothing is left).
    private static func trimmed(_ ns: NSString, _ r: NSRange) -> NSRange? {
        var s = r.location, e = NSMaxRange(r)
        while s < e, isMarker(ns.character(at: s)) || isSpace(ns.character(at: s)) { s += 1 }
        while e > s, isMarker(ns.character(at: e - 1)) || isSpace(ns.character(at: e - 1)) { e -= 1 }
        return e > s ? NSRange(location: s, length: e - s) : nil
    }

    private static func starRun(_ ns: NSString, in r: Range<Int>, nearestEnd: Bool) -> Range<Int>? {
        let idx = nearestEnd ? r.reversed().first { ns.character(at: $0) == star } : r.first { ns.character(at: $0) == star }
        guard let i = idx else { return nil }
        var lo = i, hi = i + 1
        while lo > r.lowerBound, ns.character(at: lo - 1) == star { lo -= 1 }
        while hi < r.upperBound, ns.character(at: hi) == star { hi += 1 }
        return lo..<hi
    }

    /// `offset` in the coordinates after `changes` (ascending, original coordinates). An insertion exactly at
    /// `offset` counts as before it for the selection's start, after it for its end.
    private static func shifted(_ offset: Int, _ changes: [FormatChange], insertAtIsBefore: Bool) -> Int {
        var delta = 0
        for c in changes {
            let before = c.range.length == 0
                ? (c.range.location < offset || (c.range.location == offset && insertAtIsBefore))
                : NSMaxRange(c.range) <= offset
            if before { delta += c.replacement.utf16.count - c.range.length }
        }
        return offset + delta
    }

    /// Is the mark among those a run of `run` stars around a text expresses? x1 italic, x2 bold, x3 both.
    static func isPresent(_ mark: InlineMark, run: Int) -> Bool {
        switch mark {
        case .italic: return run == 1 || run == 3
        case .bold: return run == 2 || run == 3
        case .underline: return false
        }
    }

    /// Which marks are lit for `selection` (from Core's inline spans of the lines it touches, as the Electron
    /// `formattingActive`): a span that holds the caret, or the whole selection.
    public static func active(in lex: LexDocument, selection: NSRange) -> Set<InlineMark> {
        guard !lex.lines.isEmpty else { return [] }
        let from = min(selection.location, lex.utf16Count), to = min(NSMaxRange(selection), lex.utf16Count)
        var out: Set<InlineMark> = []
        let units = lex.units
        var i = lineIndex(lex, from)
        while i < lex.lines.count, lex.lines[i].from <= max(to, from) {
            let l = lex.lines[i]
            let text = String(decoding: units[l.from..<l.to], as: UTF16.self)
            for span in parseInline(text, offset: l.from) {
                let hit = from == to ? (from >= span.from && from <= span.to) : (span.from <= from && span.to >= to)
                if hit {
                    if span.bold { out.insert(.bold) }
                    if span.italic { out.insert(.italic) }
                    if span.underline { out.insert(.underline) }
                }
            }
            i += 1
        }
        return out
    }

    private static func lineIndex(_ lex: LexDocument, _ offset: Int) -> Int {
        var lo = 0, hi = lex.lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lex.lines[mid].from <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(lo - 1, 0)
    }
}
