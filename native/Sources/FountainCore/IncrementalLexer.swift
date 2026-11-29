import Foundation

// Incremental lexing.
//
// `LexDocument` is the lexer's result for a text (source units, masked units, annotations,
// lexed lines) plus the per-line lexer state needed to resume. `apply(_:)` replaces a UTF-16
// range and brings the result up to date WITHOUT re-lexing the document, and the result is
// required to equal a full re-lex (`LexDocument(text:)` of the new text) in every field.
//
// Why it is correct (context dependence of Fountain lexing):
//  * Masking (boneyard, notes) is a left-to-right scan that is a pure function of the text from
//    any position where the scanner is outside an annotation. The scan restarts one unit before
//    the edit (or at the start of the annotation containing that unit) and stops at the first
//    position, after the edit, where the scan of the previous version was also outside an
//    annotation: from there on both scans are identical, so the old annotations are reused
//    (shifted). An edit inside a boneyard that closes or opens it therefore re-scans (and
//    re-lexes) exactly as far as the masking really changes.
//  * Line classification depends on the previous lines through `LexState` (title page, dialogue
//    block, pending title key), on the emptiness of the previous and next lines, and on the
//    very first non-empty line (title page start). The lexer restarts one line before the
//    first changed line (its "next line is empty" input changed) with the stored state, and
//    stops at the first line after the changed region whose inputs (state before, previous
//    line emptiness) equal the previous version's; later lines are carried over unchanged.

/// A replacement of a UTF-16 range of the text. Both ends must fall on scalar boundaries.
public struct TextEdit: Sendable, Equatable {
    public var range: Range<Int>
    public var replacement: String

    public init(range: Range<Int>, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

public struct RelexStats: Sendable, Equatable {
    /// Lines whose classification was recomputed (the work counter).
    public var linesClassified: Int
    public var linesTotal: Int
}

/// What `LexDocument.apply` did, in the coordinates of the NEW document.
///
/// Contract:
///  * lines with index < `changedLines.lowerBound` are identical to the previous lines
///    (same index, same offsets);
///  * lines with index >= `changedLines.upperBound` are the previous line at index
///    `index - lineDelta`, lexed identically, with `from`/`to` shifted by `offsetDelta` and
///    `line` shifted by `lineDelta`;
///  * lines inside `changedLines` were re-lexed and may differ.
public struct RelexResult: Sendable {
    public var changedLines: Range<Int>
    public var offsetDelta: Int
    public var lineDelta: Int
    public var stats: RelexStats
}

public struct LexDocument: Sendable {
    /// The source text as UTF-16 code units (exactly what JS would index).
    public private(set) var units: [UInt16]
    /// The masked text (same length as `units`).
    public private(set) var masked: [UInt16]
    public private(set) var annotations: [Annotation]
    public private(set) var lines: [LexedLine]
    /// Lexer state after each line.
    private var states: [LexState]
    private var initial: LexState

    public init(text: String) {
        self.init(units: Array(text.utf16))
    }

    public init(units: [UInt16]) {
        let (masked, annotations) = maskUnits(units)
        let lexed = lexUnits(masked)
        self.units = units
        self.masked = masked
        self.annotations = annotations
        self.lines = lexed.lines
        self.states = lexed.states
        self.initial = lexed.initial
    }

    /// The source text. O(n): decodes the units.
    public var text: String { decode(units) }
    public var maskedText: String { decode(masked) }
    public var utf16Count: Int { units.count }

    // MARK: Applying an edit

    public func applying(_ edit: TextEdit) -> (document: LexDocument, result: RelexResult) {
        var copy = self
        let result = copy.apply(edit)
        return (copy, result)
    }

    /// Applies an edit given the full new text too (as an editor holds it). Returns nil, and
    /// leaves the document untouched, when `newText` is not the current text with the edit
    /// applied.
    public mutating func apply(_ edit: TextEdit, newText: String) -> RelexResult? {
        let from = edit.range.lowerBound
        let to = edit.range.upperBound
        guard from >= 0, to <= units.count else { return nil }
        let rep = Array(edit.replacement.utf16)
        let expectedCount = units.count - (to - from) + rep.count
        let new = Array(newText.utf16)
        guard new.count == expectedCount else { return nil }
        guard new[0..<from].elementsEqual(units[0..<from]),
            new[from..<(from + rep.count)].elementsEqual(rep),
            new[(from + rep.count)...].elementsEqual(units[to...])
        else { return nil }
        return apply(edit)
    }

    @discardableResult
    public mutating func apply(_ edit: TextEdit) -> RelexResult {
        let from = edit.range.lowerBound
        let to = edit.range.upperBound
        precondition(from >= 0 && from <= to && to <= units.count, "edit range out of bounds")
        let rep = Array(edit.replacement.utf16)

        if from == to && rep.isEmpty {
            return RelexResult(
                changedLines: 0..<0, offsetDelta: 0, lineDelta: 0,
                stats: RelexStats(linesClassified: 0, linesTotal: lines.count))
        }

        let delta = rep.count - (to - from)
        let newEnd = from + rep.count
        var removedNewlines = 0
        for k in from..<to where units[k] == 0x0A { removedNewlines += 1 }
        let addedNewlines = rep.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        let newlineDelta = addedNewlines - removedNewlines

        // ── 1. Text and mask ────────────────────────────────────────────────────────────
        // Restart point: one unit before the edit (a delimiter may be completed by the edit),
        // moved back to the start of the annotation that contains that unit.
        var r = max(0, from - 1)
        let containing = lastAnnotationIndex(startingBefore: r)
        if containing >= 0, r < annotations[containing].range.to {
            r = annotations[containing].range.from
        }
        let la = lineIndex(containing: r)

        units.replaceSubrange(from..<to, with: rep)
        let oldAnnotations = annotations
        let scan = scanAnnotations(units, from: r, startLine: la, convergeFrom: newEnd) { i in
            isOutsideOldAnnotation(oldAnnotations, i - delta)
        }
        let q = scan.stoppedAt
        let oldQ = q - delta

        let keepBefore = firstAnnotationIndex(oldAnnotations, startingAtOrAfter: r)
        let keepAfter = firstAnnotationIndex(oldAnnotations, startingAtOrAfter: oldQ)
        var newAnnotations = Array(oldAnnotations[0..<keepBefore])
        newAnnotations.append(contentsOf: scan.annotations)
        for k in keepAfter..<oldAnnotations.count {
            var a = oldAnnotations[k]
            a.range.from += delta
            a.range.to += delta
            a.line += newlineDelta
            newAnnotations.append(a)
        }
        annotations = newAnnotations

        masked.replaceSubrange(from..<to, with: rep)
        for k in r..<q { masked[k] = units[k] }
        for a in scan.annotations { blank(&masked, a.range.from, a.range.to) }

        // ── 2. Line region: whole lines covering the changed text ───────────────────────
        var endNew = q
        while endNew < masked.count, masked[endNew] != 0x0A { endNew += 1 }
        let endOld = endNew - delta
        let lb = lineIndex(containing: endOld)
        let regionStart = lines[la].from
        let newSpans = splitLineSpans(masked, from: regionStart, to: endNew)
        let nr = newSpans.count
        let lineDelta = nr - (lb - la + 1)
        let oldCount = lines.count
        let total = oldCount + lineDelta
        assert(lineDelta == newlineDelta, "line delta must equal the newline delta")

        func span(_ j: Int) -> LineSpan {
            if j < la { return LineSpan(from: lines[j].from, to: lines[j].to) }
            if j < la + nr { return newSpans[j - la] }
            let old = lines[j - lineDelta]
            return LineSpan(from: old.from + delta, to: old.to + delta)
        }
        func isBlank(_ j: Int) -> Bool {
            let s = span(j)
            return isBlankUnits(masked, s.from, s.to)
        }

        // ── 3. Lexing, resumed one line before the changed region ───────────────────────
        let newInitial = LexState(
            inTitlePage: startsWithTitlePage(
                total, { j in let s = span(j); return Array(masked[s.from..<s.to]) }, isBlank),
            inDialogue: false, pendingTitleKey: false)
        let start = newInitial != initial ? 0 : max(la - 1, 0)
        var state = start == 0 ? newInitial : states[start - 1]

        var out: [LexedLine] = []
        var outStates: [LexState] = []
        var j = start
        while j < total {
            if j >= la + nr {
                let o = j - lineDelta
                if state == states[o - 1], isBlank(j - 1) == (lines[o - 1].kind == .empty) {
                    break  // inputs equal the previous version's: the rest is unchanged
                }
            }
            let s = span(j)
            out.append(
                classify(
                    raw: Array(masked[s.from..<s.to]), from: s.from, to: s.to, line: j,
                    prevEmpty: j == 0 || isBlank(j - 1), nextEmpty: j + 1 >= total || isBlank(j + 1),
                    state: &state))
            outStates.append(state)
            j += 1
        }
        let end = start + out.count  // first carried-over line, new index
        let oldEnd = end - lineDelta

        // ── 4. Splice, shift the carried-over tail ──────────────────────────────────────
        let replaced = Array(lines[start..<oldEnd])
        lines.replaceSubrange(start..<oldEnd, with: out)
        states.replaceSubrange(start..<oldEnd, with: outStates)
        if delta != 0 || lineDelta != 0 {
            var idx = end
            while idx < lines.count {
                lines[idx].from += delta
                lines[idx].to += delta
                lines[idx].line += lineDelta
                idx += 1
            }
        }
        initial = newInitial

        // ── 5. Changed range: re-lexed lines minus provably identical ones at both ends ─
        var lo = start
        var hi = end
        while lo < la, lo < hi, out[lo - start] == replaced[lo - start] { lo += 1 }
        while hi > lo, hi - 1 >= la + nr {
            let n = out[hi - 1 - start]
            let o = replaced[hi - 1 - lineDelta - start]
            guard n.from == o.from + delta, n.to == o.to + delta, n.line == o.line + lineDelta,
                n.sameLexing(as: o)
            else { break }
            hi -= 1
        }

        return RelexResult(
            changedLines: lo..<hi, offsetDelta: delta, lineDelta: lineDelta,
            stats: RelexStats(linesClassified: out.count, linesTotal: lines.count))
    }

    // MARK: Lookups

    /// Index of the line containing `offset`: the last line starting at or before it.
    private func lineIndex(containing offset: Int) -> Int {
        var lo = 0
        var hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lines[mid].from <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(lo - 1, 0)
    }

    private func lastAnnotationIndex(startingBefore offset: Int) -> Int {
        firstAnnotationIndex(annotations, startingAtOrAfter: offset) - 1
    }
}

private func firstAnnotationIndex(_ annotations: [Annotation], startingAtOrAfter offset: Int) -> Int {
    var lo = 0
    var hi = annotations.count
    while lo < hi {
        let mid = (lo + hi) / 2
        if annotations[mid].range.from < offset { lo = mid + 1 } else { hi = mid }
    }
    return lo
}

/// Whether the scanner of the given annotations visits `offset` outside any annotation.
private func isOutsideOldAnnotation(_ annotations: [Annotation], _ offset: Int) -> Bool {
    let i = firstAnnotationIndex(annotations, startingAtOrAfter: offset) - 1
    return i < 0 || offset >= annotations[i].range.to
}
