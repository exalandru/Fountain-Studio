import Foundation

// Fountain emphasis: `*italic*`, `**bold**`, `***bold italic***`, `_underline_`, `\*` escape.
// Port of src/shared/fountain/inline.ts: per-unit style mask + marker flags, rules applied
// from the longest delimiter to the shortest. Offsets are UTF-16, absolute.

private let italicBit: UInt8 = 1
private let boldBit: UInt8 = 2
private let underlineBit: UInt8 = 4

private struct Rule {
    var marker: Units
    var style: UInt8
}

/// Order matters: `***` before `**`, and `**` before `*`.
private let rules: [Rule] = [
    Rule(marker: [0x2A, 0x2A, 0x2A], style: boldBit | italicBit),
    Rule(marker: [0x2A, 0x2A], style: boldBit),
    Rule(marker: [0x2A], style: italicBit),
    Rule(marker: [0x5F], style: underlineBit),
]

public func parseInline(_ text: String, offset: Int = 0) -> [InlineSpan] {
    parseInlineUnits(units(text), offset: offset)
}

func parseInlineUnits(_ text: Units, offset: Int) -> [InlineSpan] {
    let n = text.count
    let (style, isMarker) = analyzeInline(text)

    // Group units sharing the same style. Grouping crosses removed markers: `Note\*` yields a
    // single span "Note*"; `from`/`to` bound the span within the source, markers included.
    var spans: [InlineSpan] = []
    var buffer = Units()
    var current: (bold: Bool, italic: Bool, underline: Bool, from: Int, to: Int)?

    func flush() {
        if let c = current {
            spans.append(
                InlineSpan(
                    text: decode(buffer), bold: c.bold, italic: c.italic, underline: c.underline,
                    from: c.from, to: c.to))
        }
        buffer.removeAll(keepingCapacity: true)
    }

    for i in 0..<n {
        if isMarker[i] != 0 { continue }
        let s = style[i]
        let bold = s & boldBit != 0
        let italic = s & italicBit != 0
        let underline = s & underlineBit != 0
        if let c = current, c.bold == bold, c.italic == italic, c.underline == underline {
            buffer.append(text[i])
            current!.to = offset + i + 1
            continue
        }
        flush()
        buffer.append(text[i])
        current = (bold, italic, underline, offset + i, offset + i + 1)
    }
    flush()
    return spans
}

private func analyzeInline(_ text: Units) -> (style: [UInt8], isMarker: [UInt8]) {
    let n = text.count
    var style = [UInt8](repeating: 0, count: n)
    var isMarker = [UInt8](repeating: 0, count: n)
    var escaped = [UInt8](repeating: 0, count: n)

    // Pass 1: escapes. The backslash disappears and the next unit becomes literal.
    var i = 0
    while i < n - 1 {
        let next = text[i + 1]
        if text[i] == 0x5C, next == 0x2A || next == 0x5F || next == 0x5C {
            isMarker[i] = 1
            escaped[i + 1] = 1
            i += 1
        }
        i += 1
    }

    // Pass 2: delimiter pairing, longest marker first.
    for rule in rules {
        let len = rule.marker.count
        var searchFrom = 0
        while true {
            let open = findDelimiter(text, rule.marker, searchFrom, isMarker, escaped)
            if open == -1 { break }
            let close = findDelimiter(text, rule.marker, open + len, isMarker, escaped)
            if close == -1 { break }

            let contentFrom = open + len
            // An opening delimiter cannot be followed by whitespace, nor a closing one
            // preceded by it: that is how a literal asterisk is written in Fountain.
            if contentFrom == close || contentFrom >= n || isJSSpace(text[contentFrom])
                || isJSSpace(text[close - 1])
            {
                searchFrom = open + len
                continue
            }

            for k in contentFrom..<close { style[k] |= rule.style }
            for k in open..<(open + len) { isMarker[k] = 1 }
            for k in close..<(close + len) { isMarker[k] = 1 }
            searchFrom = close + len
        }
    }
    return (style, isMarker)
}

/// Finds `marker` from `from` onwards, skipping positions consumed by a longer rule or
/// neutralised by an escape.
private func findDelimiter(
    _ text: Units, _ marker: Units, _ from: Int, _ isMarker: [UInt8], _ escaped: [UInt8]
) -> Int {
    let len = marker.count
    var i = from
    while i <= text.count - len {
        let at = indexOf(text, marker, from: i)
        if at == -1 { return -1 }
        var usable = true
        for k in at..<(at + len) where isMarker[k] != 0 || escaped[k] != 0 {
            usable = false
            break
        }
        if usable { return at }
        i = at + 1
    }
    return -1
}

/// Exact source ranges occupied by emphasis delimiters or escape backslashes.
public func inlineMarkerRanges(_ text: String, offset: Int = 0) -> [SourceRange] {
    inlineMarkerRangesUnits(units(text), offset: offset)
}

func inlineMarkerRangesUnits(_ text: Units, offset: Int) -> [SourceRange] {
    let (_, isMarker) = analyzeInline(text)
    var ranges: [SourceRange] = []
    var start = -1
    for index in 0...isMarker.count {
        if index < isMarker.count, isMarker[index] != 0 {
            if start == -1 { start = index }
        } else if start != -1 {
            ranges.append(SourceRange(from: offset + start, to: offset + index))
            start = -1
        }
    }
    return ranges
}

/// Text stripped of emphasis.
public func stripEmphasis(_ text: String) -> String {
    var out = Units()
    for span in parseInline(text) { out.append(contentsOf: span.text.utf16) }
    return decode(out)
}
