import Foundation

// Line-by-line classification of (masked) Fountain text. Port of src/shared/fountain/lexer.ts.
// Operates on UTF-16 units so every offset equals the JS index.

public struct LexedLine: Sendable {
    public var kind: LineKind
    /// Absolute UTF-16 offsets of the line in the source document, line break excluded.
    public var from: Int
    public var to: Int
    /// Zero-based line index.
    public var line: Int
    /// Raw line (of the masked text), exactly as it appears in the document.
    public var raw: String
    /// Useful text: syntax markers and surrounding whitespace removed.
    public var text: String
    /// True when a forcing character was used (`.` `!` `@` `>` `~`).
    public var forced: Bool

    public var depth: Int?
    public var sceneNumber: String?
    public var character: String?
    public var extensions: String?
    public var dual: Bool?
    public var key: String?
}

extension LexedLine: Equatable {
    /// Exact comparison: strings are compared by code units, not by canonical equivalence.
    public static func == (a: LexedLine, b: LexedLine) -> Bool {
        a.kind == b.kind && a.from == b.from && a.to == b.to && a.line == b.line
            && a.forced == b.forced && a.depth == b.depth && a.dual == b.dual
            && exactlyEqual(a.raw, b.raw) && exactlyEqual(a.text, b.text)
            && optionalExactlyEqual(a.sceneNumber, b.sceneNumber)
            && optionalExactlyEqual(a.character, b.character)
            && optionalExactlyEqual(a.extensions, b.extensions)
            && optionalExactlyEqual(a.key, b.key)
    }

    /// Equality ignoring position (`from`, `to`, `line`): the lexing result of the line itself.
    public func sameLexing(as b: LexedLine) -> Bool {
        var x = self
        x.from = b.from
        x.to = b.to
        x.line = b.line
        return x == b
    }
}

func optionalExactlyEqual(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case (let x?, let y?): return exactlyEqual(x, y)
    default: return false
    }
}

/// Lexer state carried from one line to the next.
struct LexState: Equatable, Sendable {
    /// Inside the title page.
    var inTitlePage = false
    /// Under a character cue.
    var inDialogue = false
    /// A title-page key is awaiting possible indented values.
    var pendingTitleKey = false
}

public struct CharacterParts: Sendable {
    public var name: String
    public var extensions: String
    public var dual: Bool
}

// MARK: Public helpers

/// True when the text is upper case and contains at least one letter.
public func isUpperCase(_ text: String) -> Bool { isUpperCaseUnits(units(text)) }

/// `JULIE (V.O.) ^` -> name `JULIE`, extensions `(V.O.)`, dual.
public func splitCharacter(_ text: String) -> CharacterParts {
    let parts = splitCharacterUnits(units(text))
    return CharacterParts(
        name: decode(parts.name), extensions: decode(parts.extensions), dual: parts.dual)
}

public struct RawLine: Sendable {
    public var raw: String
    public var from: Int
    public var to: Int
}

/// Splits into lines with absolute offsets. LF and CRLF, without shifting positions.
public func splitLines(_ text: String) -> [RawLine] {
    let u = units(text)
    return splitLineSpans(u, from: 0, to: u.count).map {
        RawLine(raw: decode(u[$0.from..<$0.to]), from: $0.from, to: $0.to)
    }
}

/// Lexes already masked text (see `maskAnnotations`).
public func lexDocument(masked: String) -> [LexedLine] {
    lexUnits(units(masked)).lines
}

/// Editor-side analysis: lexed lines and annotation ranges.
public struct EditorAnalysis: Sendable {
    public struct AnnotationRange: Sendable, Equatable {
        public var kind: AnnotationKind
        public var from: Int
        public var to: Int
    }
    public var lines: [LexedLine]
    public var annotations: [AnnotationRange]
}

public func analyzeForEditor(_ source: String) -> EditorAnalysis {
    let doc = LexDocument(text: source)
    return EditorAnalysis(
        lines: doc.lines,
        annotations: doc.annotations.map {
            .init(kind: $0.kind, from: $0.range.from, to: $0.range.to)
        })
}

// MARK: Line splitting

struct LineSpan {
    var from: Int
    var to: Int
}

/// Lines of `text[start..<end]`, split on `\n` only; a `\r` right before the break is excluded.
/// A trailing line break yields a final empty line, which is correct: it acts as a block
/// separator.
func splitLineSpans(_ text: Units, from start: Int, to end: Int) -> [LineSpan] {
    var out: [LineSpan] = []
    var from = start
    var i = start
    while i <= end {
        if i == end || text[i] == 0x0A {
            var to = i
            if to > from && text[to - 1] == 0x0D { to -= 1 }
            out.append(LineSpan(from: from, to: to))
            from = i + 1
            if i == end { break }
        }
        i += 1
    }
    return out
}

// MARK: Full lexing

/// Full lex of masked text: lines and the per-line state after each line.
func lexUnits(_ masked: Units) -> (lines: [LexedLine], states: [LexState], initial: LexState) {
    let spans = splitLineSpans(masked, from: 0, to: masked.count)
    let blank = spans.map { isBlankUnits(masked, $0.from, $0.to) }
    var state = LexState(
        inTitlePage: startsWithTitlePage(
            spans.count, { Array(masked[spans[$0].from..<spans[$0].to]) }, { blank[$0] }),
        inDialogue: false, pendingTitleKey: false)
    let initial = state
    var lines: [LexedLine] = []
    var states: [LexState] = []
    lines.reserveCapacity(spans.count)
    states.reserveCapacity(spans.count)
    for (i, span) in spans.enumerated() {
        lines.append(
            classify(
                raw: Array(masked[span.from..<span.to]), from: span.from, to: span.to, line: i,
                prevEmpty: i == 0 || blank[i - 1], nextEmpty: i + 1 >= spans.count || blank[i + 1],
                state: &state))
        states.append(state)
    }
    return (lines, states, initial)
}

/// A title page exists only if the first non-empty line is a `Key: Value` pair.
func startsWithTitlePage(_ count: Int, _ raw: (Int) -> Units, _ isBlank: (Int) -> Bool) -> Bool {
    var i = 0
    while i < count {
        if isBlank(i) {
            i += 1
            continue
        }
        let trimmed = jsTrim(raw(i))
        guard matchTitleKey(trimmed) != nil else { return false }
        // `INT. KITCHEN - DAY` must not be taken for a title-page key.
        return !matchesScenePrefix(trimmed)
    }
    return false
}

// MARK: Regexp ports

/// `/^(INT\.?\/EXT|I\/E|INT|EXT|EST)\b[.\s]?/i` as a boolean test.
func matchesScenePrefix(_ t: Units) -> Bool {
    // INT.?/EXT \b
    if ciMatches(t, at: 0, "INT") {
        var p = 3
        if p < t.count, t[p] == 0x2E { p += 1 }
        if p < t.count, t[p] == 0x2F, ciMatches(t, at: p + 1, "EXT"), isWordBoundary(t, p + 4) {
            return true
        }
        // INT\b  (the optional dot above cannot rescue a missing slash: `INT.` has a boundary)
        if isWordBoundary(t, 3) { return true }
    }
    if ciMatches(t, at: 0, "I/E"), isWordBoundary(t, 3) { return true }
    if ciMatches(t, at: 0, "EXT"), isWordBoundary(t, 3) { return true }
    if ciMatches(t, at: 0, "EST"), isWordBoundary(t, 3) { return true }
    return false
}

struct TitleKeyMatch {
    var key: Units
    var value: Units
}

@inline(__always)
private func isTitleKeyHead(_ u: UInt16) -> Bool {
    (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || (u >= 0xC0 && u <= 0xFF)
}

/// `/^([A-Za-zÀ-ÿ][A-Za-zÀ-ÿ0-9 _-]*):(.*)$/`
func matchTitleKey(_ t: Units) -> TitleKeyMatch? {
    guard let first = t.first, isTitleKeyHead(first) else { return nil }
    var i = 1
    while i < t.count {
        let u = t[i]
        if isTitleKeyHead(u) || (u >= 0x30 && u <= 0x39) || u == 0x20 || u == 0x5F || u == 0x2D {
            i += 1
        } else {
            break
        }
    }
    guard i < t.count, t[i] == 0x3A else { return nil }
    var k = i + 1
    while k < t.count {
        if isJSLineTerminator(t[k]) { return nil }
        k += 1
    }
    return TitleKeyMatch(key: Array(t[0..<i]), value: Array(t[(i + 1)...]))
}

/// `/\bTO:$/`
func hasTransitionSuffix(_ t: Units) -> Bool {
    let n = t.count
    guard n >= 3, t[n - 3] == 0x54, t[n - 2] == 0x4F, t[n - 1] == 0x3A else { return false }
    return isWordBoundary(t, n - 3)
}

private let bareTransitions: Set<Units> = [
    units("FADE OUT."), units("FADE OUT"), units("CUT TO BLACK."), units("CUT TO BLACK"),
    units("FADE TO BLACK."), units("FADE TO BLACK"), units("FIN"), units("THE END"),
    units("G\u{C9}N\u{C9}RIQUE FIN"),
]

func isUpperCaseUnits(_ text: Units) -> Bool {
    var hasLetter = false
    var i = 0
    while i < text.count {
        let (v, len) = scalarAt(text, i)
        if v < 0x80 {
            if v >= 0x61 && v <= 0x7A { return false }
            if v >= 0x41 && v <= 0x5A { hasLetter = true }
        } else if len == 1 && v >= 0xD800 && v <= 0xDFFF {
            // lone surrogate: not a letter, unchanged by case mapping
        } else if let s = Unicode.Scalar(v) {
            let upper = s.properties.uppercaseMapping.utf16
            if !upper.elementsEqual(text[i..<(i + len)]) { return false }
            if isLetterScalar(v) { hasLetter = true }
        }
        i += len
    }
    return hasLetter
}

func splitCharacterUnits(_ text: Units) -> (name: Units, extensions: Units, dual: Bool) {
    var rest = jsTrim(text)
    var dual = false
    if rest.last == 0x5E {
        dual = true
        rest = jsTrimEnd(Array(rest.dropLast()))
    }
    var extensions: [Units] = []
    // /\(([^()]*)\)\s*$/ : the unique candidate ends at the last non-space unit.
    while true {
        var end = rest.count
        while end > 0, isJSSpace(rest[end - 1]) { end -= 1 }
        guard end > 0, rest[end - 1] == 0x29 else { break }
        var k = end - 2
        while k >= 0, rest[k] != 0x28, rest[k] != 0x29 { k -= 1 }
        guard k >= 0, rest[k] == 0x28 else { break }
        extensions.insert(Array(rest[k..<end]), at: 0)
        rest = jsTrimEnd(Array(rest[0..<k]))
    }
    var joined = Units()
    for (idx, e) in extensions.enumerated() {
        if idx > 0 { joined.append(0x20) }
        joined.append(contentsOf: e)
    }
    return (jsTrim(rest), joined, dual)
}

private func looksLikeCharacter(_ text: Units) -> Bool {
    let name = splitCharacterUnits(text).name
    if name.isEmpty { return false }
    if matchesScenePrefix(name) { return false }
    return isUpperCaseUnits(name)
}

struct SceneHeadingParts {
    var text: Units
    var sceneNumber: Units?
}

/// Extracts the `#1A#` scene number and the heading text.
/// `/#([^#\s][^#]*)#\s*$/` : leftmost match.
func parseSceneHeadingUnits(_ text: Units) -> SceneHeadingParts {
    var i = 0
    while i < text.count {
        if text[i] == 0x23, i + 1 < text.count, text[i + 1] != 0x23, !isJSSpace(text[i + 1]) {
            var j = i + 1
            while j < text.count, text[j] != 0x23 { j += 1 }
            if j < text.count, isBlankUnits(text, j + 1, text.count) {
                return SceneHeadingParts(
                    text: jsTrim(Array(text[0..<i])),
                    sceneNumber: jsTrim(Array(text[(i + 1)..<j])))
            }
        }
        i += 1
    }
    return SceneHeadingParts(text: text, sceneNumber: nil)
}

// MARK: Classification

func classify(
    raw: Units, from: Int, to: Int, line: Int, prevEmpty: Bool, nextEmpty: Bool,
    state: inout LexState
) -> LexedLine {
    let trimmed = jsTrim(raw)
    var out = LexedLine(
        kind: .empty, from: from, to: to, line: line, raw: decode(raw), text: "", forced: false)

    // Empty line: closes the current block, and the title page if open.
    if trimmed.isEmpty {
        state.inDialogue = false
        state.pendingTitleKey = false
        if state.inTitlePage { state.inTitlePage = false }
        return out
    }

    // Title page.
    if state.inTitlePage {
        if let match = matchTitleKey(trimmed) {
            let value = jsTrim(match.value)
            state.pendingTitleKey = value.isEmpty
            out.kind = .titlePageKey
            out.key = decode(jsLowercased(jsTrim(match.key)))
            out.text = decode(value)
            return out
        }
        if state.pendingTitleKey || isJSSpace(raw[0]) {
            out.kind = .titlePageValue
            out.text = decode(trimmed)
            return out
        }
        // Neither a key nor an indented value: the title page ends here.
        state.inTitlePage = false
    }

    let first = trimmed[0]
    let last = trimmed[trimmed.count - 1]

    // Page break: before synopsis, otherwise `===` would be read as `=`.
    if trimmed.count >= 3, !trimmed.contains(where: { $0 != 0x3D }) {
        state.inDialogue = false
        out.kind = .pageBreak
        out.text = decode(trimmed)
        return out
    }

    // Section: /^(#{1,6})(.*)$/
    if first == 0x23, !trimmed.contains(where: isJSLineTerminator) {
        var hashes = 0
        while hashes < trimmed.count, trimmed[hashes] == 0x23 { hashes += 1 }
        let depth = min(hashes, 6)
        state.inDialogue = false
        out.kind = .section
        out.depth = depth
        out.text = decode(jsTrim(Array(trimmed[depth...])))
        return out
    }

    // Synopsis.
    if first == 0x3D {
        state.inDialogue = false
        out.kind = .synopsis
        out.text = decode(jsTrim(Array(trimmed.dropFirst())))
        out.forced = true
        return out
    }

    // Explicit forcing.
    if first == 0x21 {
        state.inDialogue = false
        out.kind = .action
        out.text = decode(Array(trimmed.dropFirst()))
        out.forced = true
        return out
    }

    if first == 0x2E, !(trimmed.count > 1 && trimmed[1] == 0x2E) {
        state.inDialogue = false
        let parts = parseSceneHeadingUnits(jsTrim(Array(trimmed.dropFirst())))
        out.kind = .sceneHeading
        out.text = decode(parts.text)
        out.sceneNumber = parts.sceneNumber.map(decode)
        out.forced = true
        return out
    }

    if first == 0x40 {
        let body = Array(trimmed.dropFirst())
        let parts = splitCharacterUnits(body)
        state.inDialogue = true
        out.kind = .character
        out.text = decode(jsTrim(body))
        out.character = decode(parts.name)
        out.extensions = decode(parts.extensions)
        out.dual = parts.dual
        out.forced = true
        return out
    }

    if first == 0x7E {
        out.kind = .lyrics
        out.text = decode(jsTrim(Array(trimmed.dropFirst())))
        out.forced = true
        return out
    }

    // Centered text: `> text <`
    if first == 0x3E, last == 0x3C {
        state.inDialogue = false
        out.kind = .centered
        out.text = decode(jsTrim(Array(trimmed[1..<(trimmed.count - 1)])))
        out.forced = true
        return out
    }

    if first == 0x3E {
        state.inDialogue = false
        out.kind = .transition
        out.text = decode(jsTrim(Array(trimmed.dropFirst())))
        out.forced = true
        return out
    }

    // Natural scene heading.
    if prevEmpty, matchesScenePrefix(trimmed) {
        state.inDialogue = false
        let parts = parseSceneHeadingUnits(trimmed)
        out.kind = .sceneHeading
        out.text = decode(parts.text)
        out.sceneNumber = parts.sceneNumber.map(decode)
        return out
    }

    // Dialogue block in progress.
    if state.inDialogue {
        if first == 0x28, last == 0x29 {
            out.kind = .parenthetical
        } else {
            out.kind = .dialogue
        }
        out.text = decode(trimmed)
        return out
    }

    // Natural transition: UPPER CASE ending in `TO:`.
    if prevEmpty, nextEmpty, isUpperCaseUnits(trimmed),
        hasTransitionSuffix(trimmed) || bareTransitions.contains(trimmed)
    {
        out.kind = .transition
        out.text = decode(trimmed)
        return out
    }

    // Character: upper case, blank line before, content after.
    if prevEmpty, !nextEmpty, looksLikeCharacter(trimmed) {
        let parts = splitCharacterUnits(trimmed)
        state.inDialogue = true
        out.kind = .character
        out.text = decode(trimmed)
        out.character = decode(parts.name)
        out.extensions = decode(parts.extensions)
        out.dual = parts.dual
        return out
    }

    // Default: action. Indentation is preserved.
    out.kind = .action
    out.text = decode(jsTrimEnd(raw))
    return out
}
