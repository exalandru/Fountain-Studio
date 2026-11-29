import Foundation

// Context-aware autocompletion. Port of src/renderer/editor/autocomplete.ts (the CodeMirror source)
// and of the part of @codemirror/autocomplete that decides what the author sees (`sortOptions`,
// `FuzzyMatcher`). Pure: nothing here knows a window. Line numbers below are those of
// autocomplete.ts; CodeMirror's are cited by name (node_modules/@codemirror/autocomplete/dist/index.js).
//
// Suggestions come from the document itself (`CompletionIndex`, built from the parse), the fixed
// lists are Fountain content (never translated).

/// Completion values derived from the parse, most frequent first (src/shared/analysis/index.ts).
public struct CompletionIndex: Sendable, Equatable {
    public var characters: [String]
    public var locations: [String]
    public var times: [String]

    public init(characters: [String] = [], locations: [String] = [], times: [String] = []) {
        self.characters = characters
        self.locations = locations
        self.times = times
    }
}

/// `buildCompletionIndex`: ordered by observed frequency, then by `localeCompare`.
public func buildCompletionIndex(_ screenplay: Screenplay) -> CompletionIndex {
    var times = OrderedMap<Int>()
    for scene in screenplay.scenes {
        if let time = scene.timeOfDay, !time.isEmpty {
            if !times.modify(time, { $0 += 1 }) { times[time] = 1 }
        }
    }
    func byFrequency(_ values: [(String, Int)]) -> [String] {
        stableSorted(values) { l, r in
            r.1 != l.1 ? r.1 - l.1 : jsLocaleCompare(l.0, r.0)
        }.map(\.0)
    }
    let characters = zip(screenplay.characters.keys, screenplay.characters.values).map { ($1.name, $1.speeches) }
    let locations = zip(screenplay.locations.keys, screenplay.locations.values).map { ($1.name, $1.count) }
    return CompletionIndex(
        characters: byFrequency(characters),
        locations: byFrequency(locations),
        times: byFrequency(Array(zip(times.keys, times.values))))
}

/// CodeMirror's completion `type`.
public enum SuggestionKind: String, Sendable, CaseIterable {
    case property  // title page key
    case constant  // time of day
    case variable  // location
    case function  // character
    case keyword  // scene prefix, transition
}

public struct Suggestion: Sendable, Equatable {
    public var label: String
    public var kind: SuggestionKind
    /// Added to the match score (CodeMirror's `boost`).
    public var boost: Int

    public init(label: String, kind: SuggestionKind, boost: Int) {
        self.label = label
        self.kind = kind
        self.boost = boost
    }
}

/// The `validFor` pattern of a result: while the text typed since `from` still matches it, the
/// result stays and only the filtering changes; otherwise the source is asked again.
public enum CompletionValidity: String, Sendable {
    /// `/^[A-Za-zÀ-ÿ ]*$/`
    case titleKey = "^[A-Za-zÀ-ÿ ]*$/"
    /// `/^[\p{L}\p{N}' -]*$/u` (times and locations)
    case heading = "^[\\p{L}\\p{N}' -]*$/u"
    /// `/^[\p{L}\p{N}' .()-]*$/u`
    case forcedCharacter = "^[\\p{L}\\p{N}' .()-]*$/u"
    /// `/^[\p{Lu}\p{N}' ./:()-]*$/u`
    case block = "^[\\p{Lu}\\p{N}' ./:()-]*$/u"

    public func accepts(_ typed: String) -> Bool {
        for scalar in typed.unicodeScalars {
            let v = scalar.value
            switch self {
            case .titleKey:
                if !((v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || (v >= 0xC0 && v <= 0xFF) || v == 0x20) {
                    return false
                }
            case .heading:
                if !(isLetterScalar(v) || isNumberScalar(v) || v == 0x27 || v == 0x20 || v == 0x2D) { return false }
            case .forcedCharacter:
                if !(isLetterScalar(v) || isNumberScalar(v) || [0x27, 0x20, 0x2E, 0x28, 0x29, 0x2D].contains(v)) {
                    return false
                }
            case .block:
                let upper = scalar.properties.generalCategory == .uppercaseLetter
                if !(upper || isNumberScalar(v) || [0x27, 0x20, 0x2E, 0x2F, 0x3A, 0x28, 0x29, 0x2D].contains(v)) {
                    return false
                }
            }
        }
        return true
    }
}

/// What the source answers: the options and where the replaced text starts.
public struct CompletionSource: Sendable, Equatable {
    /// UTF-16 offset in the line where the text the suggestion replaces starts (CodeMirror's `from`).
    public var from: Int
    public var options: [Suggestion]
    public var validFor: CompletionValidity
}

public enum CompletionLists {
    public static let scenePrefixes = ["INT.", "EXT.", "EST.", "INT./EXT.", "I/E."]  // autocomplete.ts:21
    public static let transitions = [  // :23
        "CUT TO:", "DISSOLVE TO:", "SMASH CUT TO:", "MATCH CUT TO:", "FADE TO:", "FONDU AU NOIR.", "FADE OUT.",
    ]
    /// `Title: `, `Draft date: `… (:79).
    public static let titleKeys: [String] = titlePageKeys.map { key in
        String(key.prefix(1)).uppercased() + String(key.dropFirst()) + ": "
    }
}

/// `options(values, type, boost)` (:33): the most frequent entries float up.
private func options(_ values: [String], _ kind: SuggestionKind, _ boost: Int) -> [Suggestion] {
    values.enumerated().map { Suggestion(label: $1, kind: kind, boost: boost - $0) }
}

// MARK: - The source (autocomplete.ts :47-145)

/// `textBefore`: the text of the caret line before the caret (UTF-16 exact).
/// `lines`: the lexed lines of the whole document; `lineIndex`: the caret line.
public func completionSource(
    lines: [LexedLine], lineIndex index: Int, textBefore: String, index completions: CompletionIndex
) -> CompletionSource? {
    let before = units(textBefore)
    // trimStart(): JS whitespace and line terminators.
    var lead = 0
    while lead < before.count, isJSSpace(before[lead]) { lead += 1 }
    let trimmed = Array(before[lead...])
    let upper = jsUppercased(trimmed)

    let previousEmpty = index == 0 || (index - 1 < lines.count && lines[index - 1].kind == .empty)  // :57-58
    let lexed: LexedLine? = index < lines.count ? lines[index] : nil

    // Title page: a key at the top of the file (:61-86).
    var beforeBody = true
    var k = 0
    while k < index, k < lines.count {
        let kind = lines[k].kind
        if kind != .empty && kind != .titlePageKey && kind != .titlePageValue {
            beforeBody = false
            break
        }
        k += 1
    }
    if lexed?.kind == .titlePageKey || (beforeBody && isLettersAndSpaces(trimmed)) {
        if !trimmed.contains(0x3A) {
            return CompletionSource(
                from: lead, options: options(CompletionLists.titleKeys, .property, 50), validFor: .titleKey)
        }
    }

    // Inside a scene heading: times after a dash, locations otherwise (:88-118).
    let isHeading =
        lexed?.kind == .sceneHeading || startsWithHeadingPrefix(trimmed) || trimmed.first == 0x2E
    if isHeading {
        if let typed = afterDash(before) {
            var known = completions.times
            for time in timesOfDay where !known.contains(where: { exactlyEqual($0, time) }) { known.append(time) }
            return CompletionSource(
                from: before.count - typed, options: options(known, .constant, 40), validFor: .heading)
        }
        if let typed = afterPrefix(before), !completions.locations.isEmpty {
            return CompletionSource(
                from: before.count - typed, options: options(completions.locations, .variable, 40),
                validFor: .heading)
        }
    }

    // Character forced with @ (:120-127).
    if trimmed.first == 0x40 {
        return CompletionSource(
            from: (before.firstIndex(of: 0x40) ?? 0) + 1, options: options(completions.characters, .function, 60),
            validFor: .forcedCharacter)
    }

    // Start of a block: character, slugline or transition (:129-143).
    if previousEmpty && upper == trimmed {
        let proposals =
            options(completions.characters, .function, 60)
            + options(CompletionLists.scenePrefixes, .keyword, 30)
            + options(CompletionLists.transitions, .keyword, 10)
        return CompletionSource(from: lead, options: proposals, validFor: .block)
    }
    return nil
}

/// `/^[A-Za-z ]*$/` (:73).
private func isLettersAndSpaces(_ u: Units) -> Bool {
    for c in u where !((c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x20) { return false }
    return true
}

/// `/^(INT|EXT|EST|I\/E)/i` (:91).
private func startsWithHeadingPrefix(_ u: Units) -> Bool {
    ciMatches(u, at: 0, "INT") || ciMatches(u, at: 0, "EXT") || ciMatches(u, at: 0, "EST") || ciMatches(u, at: 0, "I/E")
}

/// `/\s-\s*([^-]*)$/.exec(textBefore)` (:95): the length of capture 1, or nil. The match must end at
/// the end of the text, so the dash is the LAST `-`; it needs a whitespace before it, and the
/// whitespace after it is skipped.
private func afterDash(_ before: Units) -> Int? {
    guard let dash = before.lastIndex(of: 0x2D), dash >= 1, isJSSpace(before[dash - 1]) else { return nil }
    var i = dash + 1
    while i < before.count, isJSSpace(before[i]) { i += 1 }
    return before.count - i
}

/// `/^\s*(?:\.|(?:INT\.?\/EXT|I\/E|INT|EXT|EST)\.?\s*)(.*)$/i.exec(textBefore)` (:107): the length of
/// capture 1, or nil. `.` does not match a line terminator: the rest must hold none.
private func afterPrefix(_ before: Units) -> Int? {
    var i = 0
    while i < before.count, isJSSpace(before[i]) { i += 1 }
    var end: Int
    var skipSpace = true
    if i < before.count, before[i] == 0x2E {
        end = i + 1
        skipSpace = false  // the `\s*` belongs to the other alternative only
    } else if ciMatches(before, at: i, "INT") {
        var j = i + 3
        if j < before.count, before[j] == 0x2E { j += 1 }
        if ciMatches(before, at: j, "/EXT") {  // INT.?/EXT
            end = j + 4
        } else {
            end = i + 3  // INT
        }
    } else if ciMatches(before, at: i, "I/E") {
        end = i + 3
    } else if ciMatches(before, at: i, "EXT") || ciMatches(before, at: i, "EST") {
        end = i + 3
    } else {
        return nil
    }
    if skipSpace {
        if end < before.count, before[end] == 0x2E { end += 1 }
        while end < before.count, isJSSpace(before[end]) { end += 1 }
    }
    for u in before[end...] where isJSLineTerminator(u) { return nil }
    return before.count - end
}

// MARK: - Ordering (CodeMirror's sortOptions)

public struct RankedSuggestion: Sendable, Equatable {
    public var suggestion: Suggestion
    public var score: Int
}

/// What CodeMirror shows for `typed` (the text between `from` and the caret): the options the fuzzy
/// matcher accepts, best score (`match score + boost`) first, ties by `label.localeCompare`, equal
/// neighbours collapsed (`sortOptions`, index.js:769-838).
public func rankCompletions(_ options: [Suggestion], typed: String) -> [RankedSuggestion] {
    var matcher = FuzzyMatcher(pattern: units(typed))
    var scored: [RankedSuggestion] = []
    scored.reserveCapacity(options.count)
    for option in options {
        if let match = matcher.match(units(option.label)) {
            scored.append(RankedSuggestion(suggestion: option, score: match + option.boost))
        }
    }
    let sorted = stableSorted(scored) { l, r in
        l.score != r.score ? r.score - l.score : jsLocaleCompare(l.suggestion.label, r.suggestion.label)
    }
    var result: [RankedSuggestion] = []
    var previous: Suggestion?
    for entry in sorted {
        let current = entry.suggestion
        if let p = previous, exactlyEqual(p.label, current.label), p.boost == current.boost, p.kind == current.kind {
            // Same completion: the first stays (a later one replaces it only with a better score, which equal boosts exclude).
        } else {
            result.append(entry)
        }
        previous = current
    }
    return result
}

/// Port of `FuzzyMatcher` (index.js:220-345). Returns the score (more negative = worse), nil for no match.
/// The matched ranges are not needed here. The three scratch buffers of the original persist across
/// `match` calls, and `byWord.length` is read as "has anything been written yet" — a state that outlives
/// one word; it is kept so the scores are the same.
struct FuzzyMatcher {
    let pattern: Units
    var chars: [UInt32] = []
    var folded: [UInt32] = []
    var byWordLength = 0

    init(pattern: Units) {
        self.pattern = pattern
        var p = 0
        while p < pattern.count {
            let (c, size) = scalarAt(pattern, p)
            chars.append(c)
            let part = Array(pattern[p..<(p + size)])
            let upper = jsUppercased(part)
            let basis = upper == part ? jsLowercased(part) : upper
            folded.append(scalarAt(basis, 0).value)
            p += size
        }
    }

    private enum Penalty {
        static let notFull = -100, caseFold = -200, byWord = -100, notStart = -700, gap = -1100
    }

    private func charType(_ next: UInt32) -> Int {  // 0 non-word, 1 upper, 2 lower
        if next < 0xFF {
            if (next >= 48 && next <= 57) || (next >= 97 && next <= 122) { return 2 }
            return next >= 65 && next <= 90 ? 1 : 0
        }
        guard let s = Unicode.Scalar(next) else { return 0 }
        let ch = String(s)
        if ch != ch.lowercased() { return 1 }
        if ch != ch.uppercased() { return 2 }
        return 0
    }

    mutating func match(_ word: Units) -> Int? {
        if pattern.isEmpty { return Penalty.notFull }
        if word.count < pattern.count { return nil }
        let len = chars.count
        if len == 1 {
            let (first, firstSize) = scalarAt(word, 0)
            var score = firstSize == word.count ? 0 : Penalty.notFull
            if first == chars[0] {
            } else if first == folded[0] {
                score += Penalty.caseFold
            } else {
                return nil
            }
            return score
        }
        let direct = indexOf(word, pattern)
        if direct == 0 { return word.count == pattern.count ? 0 : Penalty.notFull }
        var anyTo = 0
        var anyFirst = 0
        if direct < 0 {
            var i = 0
            let e = min(word.count, 200)
            while i < e && anyTo < len {
                let (next, size) = scalarAt(word, i)
                if next == chars[anyTo] || next == folded[anyTo] {
                    if anyTo == 0 { anyFirst = i }
                    anyTo += 1
                }
                i += size
            }
            if anyTo < len { return nil }
        }
        var byWordTo = 0
        var byWordFolded = false
        var byWordFirst = -1
        var adjacentTo = 0
        var adjacentStart = -1
        var adjacentEnd = -1
        let hasLower = word.contains { $0 >= 0x61 && $0 <= 0x7A }
        var wordAdjacent = true
        var i = 0
        let e = min(word.count, 200)
        var prevType = 0
        while i < e && byWordTo < len {
            let (next, size) = scalarAt(word, i)
            if direct < 0 {
                if adjacentTo < len {
                    if next == chars[adjacentTo] || next == folded[adjacentTo] {
                        if adjacentTo == 0 { adjacentStart = i }
                        adjacentEnd = i + 1
                        adjacentTo += 1
                    } else {
                        adjacentTo = 0
                    }
                }
            }
            let t = charType(next)
            if i == 0 || (t == 1 && hasLower) || (prevType == 0 && t != 0) {
                if chars[byWordTo] == next || (folded[byWordTo] == next && { byWordFolded = true; return true }()) {
                    if byWordTo == 0 { byWordFirst = i }
                    byWordTo += 1
                    byWordLength = max(byWordLength, byWordTo)
                } else if byWordLength > 0 {
                    wordAdjacent = false
                }
            }
            prevType = t
            i += size
        }
        if byWordTo == len && byWordFirst == 0 && wordAdjacent {
            return Penalty.byWord + (byWordFolded ? Penalty.caseFold : 0) - word.count
        }
        if adjacentTo == len && adjacentStart == 0 {
            return Penalty.caseFold - word.count + (adjacentEnd == word.count ? 0 : Penalty.notFull)
        }
        if direct > -1 { return Penalty.notStart - word.count }
        if adjacentTo == len { return Penalty.caseFold + Penalty.notStart - word.count }
        if byWordTo == len {
            return Penalty.byWord + (byWordFolded ? Penalty.caseFold : 0) + Penalty.notStart
                + (wordAdjacent ? 0 : Penalty.gap) - word.count
        }
        return len == 2 ? nil : (anyFirst != 0 ? Penalty.notStart : 0) + Penalty.caseFold + Penalty.gap - word.count
    }
}

// MARK: - Over a lexed document

extension LexDocument {
    /// The source at `caret` (UTF-16 offset): the caret line and the text before the caret on it.
    /// `from` of the result is a document offset.
    public func completionSource(caret: Int, index: CompletionIndex) -> (source: CompletionSource, from: Int)? {
        guard !lines.isEmpty, caret >= 0, caret <= utf16Count else { return nil }
        // Binary search: the last line starting at or before the caret.
        var lo = 0
        var hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lines[mid].from <= caret { lo = mid + 1 } else { hi = mid }
        }
        let i = max(lo - 1, 0)
        let line = lines[i]
        guard caret <= line.to else { return nil }
        let before = decode(units[line.from..<caret])
        guard
            let source = FountainCore.completionSource(lines: lines, lineIndex: i, textBefore: before, index: index)
        else { return nil }
        return (source, line.from + source.from)
    }
}
