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
    /// nil for an empty selection (the caller says "select text first"). Removes the marks when they already
    /// surround the selection, wraps it otherwise.
    ///
    /// One deliberate difference from the Electron code: the check counts the run of the marker character next to
    /// the selection, so `**x**` + italic wraps (`***x***`) instead of removing one star on each side (which turned
    /// bold into italic), and `***x***` + bold removes two stars (leaving italic).
    public static func edit(_ mark: InlineMark, in text: String, selection: NSRange) -> FormatEdit? {
        guard selection.length > 0 else { return nil }
        let ns = text as NSString
        let m = mark.marker
        let n = m.utf16.count
        let char = m.utf16.first!
        let from = selection.location, to = NSMaxRange(selection)
        let before = run(ns, char: char, endingAt: from)
        let after = run(ns, char: char, startingAt: to)
        let surrounded = min(before, after)
        if isPresent(mark, run: surrounded) {
            return FormatEdit(
                changes: [
                    FormatChange(range: NSRange(location: from - n, length: n), replacement: ""),
                    FormatChange(range: NSRange(location: to, length: n), replacement: ""),
                ],
                selection: NSRange(location: from - n, length: selection.length))
        }
        let inner = ns.substring(with: selection)
        return FormatEdit(
            changes: [FormatChange(range: selection, replacement: m + inner + m)],
            selection: NSRange(location: from + n, length: selection.length))
    }

    /// Is the mark among those a run of `run` marker characters around a text expresses?
    /// `*` x1 italic, x2 bold, x3 bold + italic; `_` x1 underline (a longer run is not a mark of ours).
    static func isPresent(_ mark: InlineMark, run: Int) -> Bool {
        switch mark {
        case .italic: return run == 1 || run == 3
        case .bold: return run == 2 || run == 3
        case .underline: return run == 1
        }
    }

    private static func run(_ ns: NSString, char: unichar, endingAt end: Int) -> Int {
        var k = 0
        while end - k - 1 >= 0, ns.character(at: end - k - 1) == char { k += 1 }
        return k
    }

    private static func run(_ ns: NSString, char: unichar, startingAt start: Int) -> Int {
        var k = 0
        while start + k < ns.length, ns.character(at: start + k) == char { k += 1 }
        return k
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
