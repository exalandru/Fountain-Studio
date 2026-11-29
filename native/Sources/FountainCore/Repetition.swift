import Foundation

// Port of src/shared/repetition/index.ts: literal repetition (recurring phrases) and the scene
// digest. Deterministic.
//
// Tokens are interned to integers (by exact code units). The TS tests "phrase P contains phrase
// Q" on strings padded with spaces; as tokens never contain a space this is exactly "Q is a
// contiguous run of P's tokens", which is what the integer arrays compare.

/// What the analyses read of a scene (`SceneView`).
public struct SceneView: Sendable {
    public var number: String
    public var heading: String
    /// The location alone: no prefix, no time of day.
    public var location: String
    public var elements: [Element]

    public init(number: String, heading: String, location: String, elements: [Element]) {
        self.number = number
        self.heading = heading
        self.location = location
        self.elements = elements
    }

    public init(_ scene: Scene) {
        self.init(
            number: scene.number, heading: scene.heading, location: scene.location,
            elements: scene.elements)
    }
}

public enum RepetitionScope: String, Sendable {
    case dialogue, action
}

public enum RepetitionAttribution: String, Sendable {
    case signature, spread
}

public struct RepetitionOccurrence: Sendable {
    public var sceneNumber: String
    public var heading: String
    /// 1-based scene position.
    public var sceneIndex: Int
    public var speaker: String?
    /// The whole element the phrase was found in.
    public var text: String
    public var range: SourceRange
}

public struct RepeatedPhrase: Sendable {
    /// Normalised: lower case, single spaces, straight apostrophes.
    public var phrase: String
    public var length: Int
    public var scope: RepetitionScope
    /// How many blocks hold the phrase, always the full count.
    public var total: Int
    /// The first 30 of them.
    public var occurrences: [RepetitionOccurrence]
    public var speakers: [String]
    public var attribution: RepetitionAttribution
    /// Scenes between the first and last occurrence.
    public var span: Int
}

public struct RepetitionReport: Sendable {
    public var phrases: [RepeatedPhrase]
    public var wordCount: Int
    public var truncated: Bool
}

public struct RepetitionOptions: Sendable {
    public var minLength: Int?
    public var maxLength: Int?
    public var minOccurrences: Int?

    public init(minLength: Int? = nil, maxLength: Int? = nil, minOccurrences: Int? = nil) {
        self.minLength = minLength
        self.maxLength = maxLength
        self.minOccurrences = minOccurrences
    }
}

private let defaultMinLength = 4
private let defaultMaxLength = 10
private let defaultMinOccurrences = 2
private let functionWordDispersion = 0.25
private let minFunctionWordBlocks = 8
private let maxFunctionWords = 40
private let minContentWords = 2
private let maxCandidates = 4_000
private let maxPhrases = 200
private let maxOccurrences = 30

private struct Unit {
    var tokens: [Int]
    var scope: RepetitionScope
    var occurrence: RepetitionOccurrence
}

private struct Candidate {
    var tokens: [Int]
    var scope: RepetitionScope
    /// Indexes into the units: the occurrences, in order.
    var occurrences: [Int]
}

private struct PhraseKey: Hashable {
    var scope: RepetitionScope
    var tokens: [Int]
}

private struct GroupKey: Hashable {
    var scope: RepetitionScope
    var starts: [Int]
}

private struct BucketKey: Hashable {
    var scope: RepetitionScope
    var count: Int
}

/// Straight apostrophes and lower case.
private func normalise(_ token: String) -> String {
    var replaced = String.UnicodeScalarView()
    for s in token.unicodeScalars { replaced.append(s.value == 0x2019 ? "'" : s) }
    return jsToLowerCase(String(replaced))
}

private func scopeOf(_ element: Element) -> RepetitionScope? {
    switch element.kind {
    case .dialogue: return .dialogue
    case .action: return .action
    default: return nil
    }
}

/// Contiguous run of `needle` in `hay`.
private func contains(_ hay: [Int], _ needle: [Int]) -> Bool {
    if needle.count > hay.count { return false }
    if needle.isEmpty { return true }
    var i = 0
    while i + needle.count <= hay.count {
        if hay[i] == needle[0] {
            var k = 1
            while k < needle.count, hay[i + k] == needle[k] { k += 1 }
            if k == needle.count { return true }
        }
        i += 1
    }
    return false
}

/// The shortest sequence covering both, when they overlap or one holds the other.
private func join(_ a: [Int], _ b: [Int]) -> [Int]? {
    if contains(a, b) { return a }
    if contains(b, a) { return b }
    var overlap = min(a.count, b.count) - 1
    while overlap >= 1 {
        if Array(a[(a.count - overlap)...]) == Array(b[0..<overlap]) {
            return a + Array(b[overlap...])
        }
        if Array(b[(b.count - overlap)...]) == Array(a[0..<overlap]) {
            return b + Array(a[overlap...])
        }
        overlap -= 1
    }
    return nil
}

/// Finds phrases that recur word for word (`findRepeatedPhrases`).
public func findRepeatedPhrases(
    _ scenes: [SceneView], options: RepetitionOptions = RepetitionOptions()
) -> RepetitionReport {
    let minLength = max(2, options.minLength ?? defaultMinLength)
    let maxLength = max(minLength, options.maxLength ?? defaultMaxLength)
    let minOccurrences = max(2, options.minOccurrences ?? defaultMinOccurrences)

    // Interned, normalised tokens.
    var tokenIds: [ExactString: Int] = [:]
    var tokenStrings: [String] = []
    func tokenId(_ word: String) -> Int {
        let normal = normalise(word)
        let key = ExactString(value: normal)
        if let id = tokenIds[key] { return id }
        tokenIds[key] = tokenStrings.count
        tokenStrings.append(normal)
        return tokenStrings.count - 1
    }

    var units: [Unit] = []
    for (index, scene) in scenes.enumerated() {
        for element in scene.elements {
            guard let scope = scopeOf(element) else { continue }
            let tokens = tokenizeWords(stripEmphasis(element.text)).map(tokenId)
            if tokens.isEmpty { continue }
            units.append(
                Unit(
                    tokens: tokens, scope: scope,
                    occurrence: RepetitionOccurrence(
                        sceneNumber: scene.number, heading: scene.heading, sceneIndex: index + 1,
                        speaker: element.speaker, text: element.text,
                        range: SourceRange(from: element.range.from, to: element.range.to))))
        }
    }
    let wordCount = units.reduce(0) { $0 + $1.tokens.count }

    // The document's own function words: those spread over a quarter of its distinct blocks.
    var distinctSeen = Set<[Int]>()
    var distinct: [[Int]] = []
    for unit in units where distinctSeen.insert(unit.tokens).inserted {
        distinct.append(unit.tokens)
    }
    var blockCount: [Int: Int] = [:]
    var blockOrder: [Int] = []
    for tokens in distinct {
        var seen = Set<Int>()
        for token in tokens where seen.insert(token).inserted {
            if blockCount[token] == nil { blockOrder.append(token) }
            blockCount[token, default: 0] += 1
        }
    }
    let threshold = max(
        Double(distinct.count) * functionWordDispersion, Double(minFunctionWordBlocks))
    let common = Set(
        stableSorted(blockOrder.filter { Double(blockCount[$0]!) >= threshold }) { l, r in
            blockCount[r]! != blockCount[l]!
                ? blockCount[r]! - blockCount[l]!
                : jsLocaleCompare(tokenStrings[l], tokenStrings[r])
        }.prefix(maxFunctionWords))

    // Every window of every allowed length, grouped by phrase.
    var groupIndex: [PhraseKey: Int] = [:]
    var grouped: [Candidate] = []
    for (unitIndex, unit) in units.enumerated() {
        let limit = min(maxLength, unit.tokens.count)
        if minLength > limit { continue }
        for length in minLength...limit {
            var start = 0
            while start + length <= unit.tokens.count {
                let window = Array(unit.tokens[start..<(start + length)])
                start += 1
                if window.reduce(0, { $0 + (common.contains($1) ? 0 : 1) }) < minContentWords {
                    continue
                }
                let key = PhraseKey(scope: unit.scope, tokens: window)
                if let i = groupIndex[key] {
                    // A phrase repeated inside one element counts once for it.
                    if grouped[i].occurrences.last != unitIndex {
                        grouped[i].occurrences.append(unitIndex)
                    }
                } else {
                    groupIndex[key] = grouped.count
                    grouped.append(
                        Candidate(tokens: window, scope: unit.scope, occurrences: [unitIndex]))
                }
            }
        }
    }

    var candidates = grouped.filter { $0.occurrences.count >= minOccurrences }
    candidates = stableSorted(candidates) { a, b in
        a.occurrences.count != b.occurrences.count
            ? b.occurrences.count - a.occurrences.count : b.tokens.count - a.tokens.count
    }
    let truncated = candidates.count > maxCandidates
    candidates = Array(candidates.prefix(maxCandidates))

    // mergeOverlapping
    var groupOrder: [GroupKey] = []
    var groups: [GroupKey: [Candidate]] = [:]
    for candidate in candidates {
        let key = GroupKey(
            scope: candidate.scope,
            starts: candidate.occurrences.map { units[$0].occurrence.range.from })
        if groups[key] == nil { groupOrder.append(key) }
        groups[key, default: []].append(candidate)
    }
    var merged: [Candidate] = []
    for key in groupOrder {
        let ordered = stableSorted(groups[key]!) { $1.tokens.count - $0.tokens.count }
        var built: [Candidate] = []
        for candidate in ordered {
            var absorbed = false
            for index in built.indices {
                if let combined = join(built[index].tokens, candidate.tokens) {
                    built[index].tokens = combined
                    absorbed = true
                    break
                }
            }
            if !absorbed { built.append(candidate) }
        }
        merged.append(contentsOf: built)
    }

    // keepMaximal
    var bucketOrder: [BucketKey] = []
    var buckets: [BucketKey: [Candidate]] = [:]
    for candidate in merged {
        let key = BucketKey(scope: candidate.scope, count: candidate.occurrences.count)
        if buckets[key] == nil { bucketOrder.append(key) }
        buckets[key, default: []].append(candidate)
    }
    var kept: [Candidate] = []
    for key in bucketOrder {
        let ordered = stableSorted(buckets[key]!) { $1.tokens.count - $0.tokens.count }
        var survivors: [Candidate] = []
        for candidate in ordered {
            let contained = survivors.contains {
                $0.tokens.count > candidate.tokens.count && contains($0.tokens, candidate.tokens)
            }
            if !contained { survivors.append(candidate) }
        }
        kept.append(contentsOf: survivors)
    }

    let described = kept.map { candidate -> RepeatedPhrase in
        var speakers: [String] = []
        for index in candidate.occurrences {
            if let speaker = units[index].occurrence.speaker, !speaker.isEmpty,
                !speakers.contains(where: { exactlyEqual($0, speaker) })
            {
                speakers.append(speaker)
            }
        }
        let sceneIndexes = candidate.occurrences.map { units[$0].occurrence.sceneIndex }
        return RepeatedPhrase(
            phrase: candidate.tokens.map { tokenStrings[$0] }.joined(separator: " "),
            length: candidate.tokens.count,
            scope: candidate.scope,
            total: candidate.occurrences.count,
            occurrences: candidate.occurrences.prefix(maxOccurrences).map { units[$0].occurrence },
            speakers: speakers,
            attribution: speakers.count == 1 ? .signature : .spread,
            span: sceneIndexes.max()! - sceneIndexes.min()!)
    }
    let phrases = stableSorted(described) { a, b in
        if a.total != b.total { return b.total - a.total }
        if a.length != b.length { return b.length - a.length }
        if a.span != b.span { return a.span - b.span }
        return jsLocaleCompare(a.phrase, b.phrase)
    }

    return RepetitionReport(
        phrases: Array(phrases.prefix(maxPhrases)), wordCount: wordCount,
        truncated: truncated || phrases.count > maxPhrases)
}

/// Longest first action line kept per scene, in characters.
private let digestActionLength = 160

/// A compact, one-line-per-scene reading of the screenplay's shape (`buildSceneDigest`).
public func buildSceneDigest(_ scenes: [SceneView]) -> String {
    func slice(_ text: String) -> String {
        decode(Array(text.utf16.prefix(digestActionLength)))
    }
    return scenes.enumerated().map { index, scene -> String in
        var speakers: [String] = []
        var synopsis = ""
        var action = ""
        var words = 0
        for element in scene.elements {
            words += tokenizeWords(element.text).count
            if element.kind == .synopsis && synopsis.isEmpty { synopsis = element.text }
            if element.kind == .action && action.isEmpty { action = element.text }
            if let speaker = element.speaker, !speaker.isEmpty,
                !speakers.contains(where: { exactlyEqual($0, speaker) })
            {
                speakers.append(speaker)
            }
        }
        var parts = [
            "\(scene.number) | \(scene.heading)", "\(words) mots",
            speakers.isEmpty ? "\u{2014}" : speakers.joined(separator: ", "),
        ]
        if !synopsis.isEmpty {
            parts.append("synopsis: " + slice(synopsis))
        } else if !action.isEmpty {
            parts.append("action: " + slice(action))
        }
        return "\(index + 1). " + parts.joined(separator: " | ")
    }.joined(separator: "\n")
}
