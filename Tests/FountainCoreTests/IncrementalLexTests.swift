import Foundation
import Testing

import FountainCore

// The incremental re-lex must EQUAL a full re-lex after every edit, and the reported changed
// range must cover every line that actually changed. The reference is the public full path
// (`maskAnnotations` + `lexDocument(masked:)`), whose parity with the TS is proven by the goldens.

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Everything the incremental path must reproduce, computed by the full path.
func fullReference(_ units: [UInt16]) -> (lines: [LexedLine], annotations: [Annotation], masked: [UInt16]) {
    let text = String(decoding: units, as: UTF16.self)
    let mask = maskAnnotations(text)
    return (lexDocument(masked: mask.masked), mask.annotations, Array(mask.masked.utf16))
}

/// First difference between the incremental document and a full re-lex, or nil.
func differenceFromFull(_ doc: LexDocument) -> String? {
    let ref = fullReference(doc.units)
    if doc.masked != ref.masked { return "masked text differs" }
    if doc.annotations.count != ref.annotations.count {
        return "annotation count \(doc.annotations.count) vs \(ref.annotations.count)"
    }
    for (i, (a, b)) in zip(doc.annotations, ref.annotations).enumerated() where a != b {
        return "annotation \(i): \(a) vs \(b)"
    }
    if doc.lines.count != ref.lines.count {
        return "line count \(doc.lines.count) vs \(ref.lines.count)"
    }
    for (i, (a, b)) in zip(doc.lines, ref.lines).enumerated() where a != b {
        return "line \(i): incremental \(a) vs full \(b)"
    }
    return nil
}

/// Checks the `RelexResult` contract against the previous lines.
func contractViolation(old: [LexedLine], new: [LexedLine], _ r: RelexResult) -> String? {
    if new.count != old.count + r.lineDelta { return "line count does not follow lineDelta" }
    let lo = r.changedLines.lowerBound
    let hi = r.changedLines.upperBound
    if lo < 0 || hi > new.count || lo > hi { return "changed range \(r.changedLines) out of bounds" }
    for j in 0..<lo where new[j] != old[j] { return "line \(j) changed but lies before \(r.changedLines)" }
    for j in hi..<new.count {
        let o = old[j - r.lineDelta]
        var shifted = o
        shifted.from += r.offsetDelta
        shifted.to += r.offsetDelta
        shifted.line += r.lineDelta
        if new[j] != shifted { return "line \(j) changed but lies after \(r.changedLines)" }
    }
    return nil
}

func applyToUnits(_ units: [UInt16], _ edit: TextEdit) -> [UInt16] {
    var out = units
    out.replaceSubrange(edit.range, with: Array(edit.replacement.utf16))
    return out
}

private let snippets: [String] = [
    "/*", "*/", "[[", "]]", "\n", "\n\n", "\r\n", "\r", "^", " ^", "Title: T\n", "Title:", "JULIE",
    "JULIE\n", "INT. A - DAY", "(x)", "= syn", "#", "===", ".", "@", "~", ">", "<", "!", "x", "ab ",
    "\u{1F600}", "e\u{301}", "*", "_", "TO:", "CUT TO:", "    ", "\t", "/", "[", "]", "Key: v",
    "  indented", "\u{C9}LODIE", "/* a\nb */", "[[note]]", "*/\n", "\n/*",
]

private let interesting: Set<UInt16> = [0x2F, 0x2A, 0x5B, 0x5D, 0x0A, 0x0D, 0x5E, 0x3A, 0x28, 0x29]

/// A random edit on scalar boundaries.
func randomEdit(_ units: [UInt16], _ rng: inout SplitMix64) -> TextEdit {
    func boundary(_ p: Int) -> Int {
        var p = min(max(p, 0), units.count)
        if p > 0, p < units.count, units[p] >= 0xDC00, units[p] <= 0xDFFF, units[p - 1] >= 0xD800,
            units[p - 1] <= 0xDBFF
        {
            p -= 1
        }
        return p
    }
    var pos = Int.random(in: 0...units.count, using: &rng)
    if Int.random(in: 0..<2, using: &rng) == 0, !units.isEmpty {
        // Bias towards characters that change the lexing context.
        var k = 0
        while k < 400, pos + k < units.count, !interesting.contains(units[pos + k]) { k += 1 }
        pos = min(pos + k, units.count)
    }
    let kind = Int.random(in: 0..<100, using: &rng)
    let from = boundary(pos)
    var length = 0
    if kind >= 40 {
        let r = Int.random(in: 0..<100, using: &rng)
        length = r < 70 ? Int.random(in: 1...6, using: &rng) : r < 95 ? Int.random(in: 1...60, using: &rng) : Int.random(in: 1...400, using: &rng)
    }
    let to = boundary(min(from + length, units.count))
    var replacement = ""
    if kind < 65 {
        replacement = snippets[Int.random(in: 0..<snippets.count, using: &rng)]
        if Int.random(in: 0..<4, using: &rng) == 0 {
            replacement += snippets[Int.random(in: 0..<snippets.count, using: &rng)]
        }
    }
    return TextEdit(range: from..<to, replacement: replacement)
}

@Suite struct IncrementalLexTests {
    /// Applies `edit` through the incremental API and checks everything; returns the new doc.
    @discardableResult
    private func step(_ doc: LexDocument, _ edit: TextEdit, _ label: String) -> LexDocument {
        let newUnits = applyToUnits(doc.units, edit)
        let newText = String(decoding: newUnits, as: UTF16.self)
        var next = doc
        guard let result = next.apply(edit, newText: newText) else {
            Issue.record("\(label): newText rejected")
            return doc
        }
        #expect(next.units == newUnits, "\(label): text")
        if let d = differenceFromFull(next) { Issue.record("\(label): \(d) (edit \(edit))") }
        if let v = contractViolation(old: doc.lines, new: next.lines, result) {
            Issue.record("\(label): \(v) (edit \(edit))")
        }
        return next
    }

    @Test func rejectsATextThatIsNotTheEditedText() {
        var doc = LexDocument(text: "INT. A - DAY\n\nHello.")
        let before = doc.units
        #expect(doc.apply(TextEdit(range: 0..<0, replacement: "x"), newText: "INT. A - DAY\n\nHello.") == nil)
        #expect(doc.units == before)
    }

    @Test func noOpEditChangesNothing() {
        var doc = LexDocument(text: "INT. A - DAY\n\nHello.")
        let r = doc.apply(TextEdit(range: 3..<3, replacement: ""))
        #expect(r.changedLines.isEmpty && r.stats.linesClassified == 0)
    }

    /// Hand-written context-dependent scenarios.
    @Test func contextDependentScenarios() throws {
        let base = "Title: T\n\nINT. A - DAY\n\nHe walks.\n\nJULIE\nHello there.\n\nMARC\nHi.\n\n/* old\ncut */\n\nEnd."
        func at(_ doc: LexDocument, _ needle: String, after: Int = 0) -> Int {
            let hay = doc.units
            return indexOfUnits(hay, Array(needle.utf16), from: after)
        }
        var doc = LexDocument(text: base)
        func run(_ label: String, _ make: (LexDocument) -> TextEdit) {
            doc = step(doc, make(doc), label)
        }
        run("open a boneyard in an action line") { d in
            let p = at(d, "He walks"); return TextEdit(range: p..<p, replacement: "/*")
        }
        run("close it again") { d in
            let p = at(d, "/*He"); return TextEdit(range: p..<(p + 2), replacement: "")
        }
        run("open a note by typing two brackets") { d in
            let p = at(d, "walks."); return TextEdit(range: p..<p, replacement: "[")
        }
        run("second bracket") { d in
            let p = at(d, "[walks"); return TextEdit(range: (p + 1)..<(p + 1), replacement: "[")
        }
        run("close the note") { d in
            let p = at(d, "walks."); return TextEdit(range: (p + 6)..<(p + 6), replacement: "]]")
        }
        run("remove the note") { d in
            let p = at(d, "[[walks"); return TextEdit(range: p..<(p + 2), replacement: "")
        }
        run("break the boneyard closer by typing between * and /") { d in
            let p = at(d, "*/"); return TextEdit(range: (p + 1)..<(p + 1), replacement: "x")
        }
        run("repair it") { d in
            let p = at(d, "*x/"); return TextEdit(range: (p + 1)..<(p + 2), replacement: "")
        }
        run("dual dialogue marker") { d in
            let p = at(d, "MARC"); return TextEdit(range: (p + 4)..<(p + 4), replacement: " ^")
        }
        run("blank line between cue and dialogue") { d in
            let p = at(d, "JULIE\n") + 6; return TextEdit(range: p..<p, replacement: "\n")
        }
        run("remove it") { d in
            let p = at(d, "JULIE\n\n") + 6; return TextEdit(range: p..<(p + 1), replacement: "")
        }
        run("remove the title page key") { d in
            TextEdit(range: 0..<3, replacement: "")
        }
        run("restore a title page") { d in
            TextEdit(range: 0..<0, replacement: "Tit")
        }
        run("blank line before the title page") { d in
            TextEdit(range: 0..<0, replacement: "\n\n")
        }
        run("join two lines by deleting a newline") { d in
            let p = at(d, "Hello there."); return TextEdit(range: (p - 1)..<p, replacement: " ")
        }
        run("replace across the whole middle") { d in
            TextEdit(range: 10..<(d.units.count - 10), replacement: "\n\nINT. B - NIGHT\n\n/*")
        }
        run("empty everything") { d in TextEdit(range: 0..<d.units.count, replacement: "") }
        run("from empty") { d in TextEdit(range: 0..<0, replacement: base) }
    }

    @Test func crlfEditsAcrossTheLineBreak() {
        var doc = LexDocument(text: "INT. A - DAY\r\n\r\nHello.\r\nBye.\r\n")
        // Insert between \r and \n, delete the \r, insert a lone \r.
        doc = step(doc, TextEdit(range: 13..<13, replacement: "x"), "between CR and LF")
        doc = step(doc, TextEdit(range: 13..<14, replacement: ""), "remove it")
        doc = step(doc, TextEdit(range: 12..<13, replacement: ""), "delete the CR")
        doc = step(doc, TextEdit(range: 12..<12, replacement: "\r"), "re-insert it")
        doc = step(doc, TextEdit(range: 14..<14, replacement: "\r"), "lone CR")
    }

    /// The witness: >= 2000 seeded random edits, incremental == full after each one.
    @Test func randomEditsEqualAFullRelexAndTheChangedRangeCoversEveryChange() throws {
        // (fixture, edits). The 120-page script is full-lexed after every edit, hence fewer.
        let plan: [(String, Int)] = [
            ("complet", 450), ("boneyard-nested", 450), ("dual-dialogue", 350), ("title-only", 250),
            ("nfd", 200), ("astral", 200), ("crlf", 250), ("inline-edge", 150), ("empty", 100),
            ("quirks-body", 350), ("title-edge", 120), ("title-late", 80), ("generated-120pages", 150),
        ]
        var rng = SplitMix64(seed: 0xF0_017A_1D_2026)
        var total = 0
        var annotationChanges = 0
        var lineCountChanges = 0
        var wide = 0
        var titleFlips = 0
        for (fixture, edits) in plan {
            let original = LexDocument(text: try Resources.fixtureText(fixture))
            var doc = original
            for n in 0..<edits {
                if n % 60 == 59 { doc = original }  // keep documents near their original shape
                let edit = randomEdit(doc.units, &rng)
                let before = doc
                doc = step(doc, edit, "\(fixture)#\(n)")
                total += 1
                if before.annotations.count != doc.annotations.count { annotationChanges += 1 }
                if before.lines.count != doc.lines.count { lineCountChanges += 1 }
                if doc.lines.count > 40, doc.lines.count == before.lines.count {
                    let changed = zip(before.lines, doc.lines).filter { $0 != $1 }.count
                    if changed > 8 { wide += 1 }
                }
                if (before.lines.first?.kind == .titlePageKey) != (doc.lines.first?.kind == .titlePageKey) {
                    titleFlips += 1
                }
            }
        }
        #expect(total >= 2000)
        // The run must really have exercised the context-dependent paths.
        #expect(annotationChanges > 100, "annotation set changed in \(annotationChanges) edits")
        #expect(lineCountChanges > 200, "line count changed in \(lineCountChanges) edits")
        #expect(wide > 5, "edits with long-range effect: \(wide)")
        #expect(titleFlips > 5, "title page appeared/disappeared: \(titleFlips)")
        print("INCREMENTAL-WITNESS edits=\(total) annotationChanges=\(annotationChanges) lineCountChanges=\(lineCountChanges) wide=\(wide) titleFlips=\(titleFlips)")
    }

    /// Not a full re-lex in disguise: a single-character edit in an ordinary action line of the
    /// 120-page script re-classifies a handful of lines.
    ///
    /// Bound chosen: at most 3 lines. The edited line, its predecessor (its "next line is
    /// empty" input may change) and one following line before the lexer state converges.
    @Test func singleCharacterEditInAnActionLineStaysLocal() throws {
        let original = LexDocument(text: try Resources.fixtureText("generated-120pages"))
        #expect(original.lines.count > 6000)
        let needle = Array("and a second line for good measure.".utf16)
        var checked = 0
        var worst = 0
        var from = 0
        while checked < 40 {
            let at = indexOfUnits(original.units, needle, from: from)
            if at < 0 { break }
            from = at + needle.count + 2000  // spread the probes over the script
            for edit in [
                TextEdit(range: (at + 5)..<(at + 5), replacement: "x"),  // insert a character
                TextEdit(range: (at + 5)..<(at + 6), replacement: ""),  // delete a character
                TextEdit(range: (at + 5)..<(at + 6), replacement: "Z"),  // replace a character
            ] {
                var doc = original
                let result = doc.apply(edit)
                worst = max(worst, result.stats.linesClassified)
                #expect(
                    result.stats.linesClassified <= 3,
                    "classified \(result.stats.linesClassified) lines for \(edit)")
                #expect(result.changedLines.count <= 2)
                if let d = differenceFromFull(doc) { Issue.record("\(d)") }
            }
            checked += 1
        }
        #expect(checked == 40)
        print("INCREMENTAL-BOUND probes=\(checked * 3) worstLinesClassified=\(worst) totalLines=\(original.lines.count)")
    }
}

func indexOfUnits(_ hay: [UInt16], _ needle: [UInt16], from: Int = 0) -> Int {
    guard !needle.isEmpty, hay.count >= needle.count else { return -1 }
    var i = max(from, 0)
    while i <= hay.count - needle.count {
        if hay[i] == needle[0], hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
        i += 1
    }
    return -1
}
