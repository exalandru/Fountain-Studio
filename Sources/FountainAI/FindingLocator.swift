import FountainCore
import Foundation

// Findings linked to the text: a finding quotes a passage of a scene; clicking it selects that passage.

public struct SceneSpan: Sendable, Equatable {
    public var number: String
    public var heading: String
    /// UTF-16 range of the scene in the document (heading line included).
    public var range: NSRange
    public init(number: String, heading: String, range: NSRange) {
        self.number = number
        self.heading = heading
        self.range = range
    }
}

public struct LocatedReference: Equatable, Sendable {
    /// The quoted passage when it was found; otherwise the scene's first line.
    public var range: NSRange
    public var quoteFound: Bool
}

/// Lower-cased, diacritics folded, curly quotes straightened, whitespace runs collapsed; every normalised unit
/// remembers the UTF-16 offset of the source character it came from.
private func normalise(_ text: NSString, in range: NSRange) -> (units: [UInt16], origin: [Int], end: [Int]) {
    var units: [UInt16] = []
    var origin: [Int] = []
    var end: [Int] = []
    var lastSpace = true
    text.enumerateSubstrings(in: range, options: .byComposedCharacterSequences) { piece, r, _, _ in
        guard let piece else { return }
        var folded = foldDiacritics(piece).lowercased()
        folded = folded.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{00AB}", with: "\"").replacingOccurrences(of: "\u{00BB}", with: "\"")
        if folded.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) || $0.value == 0xA0 }) {
            if !lastSpace { units.append(0x20); origin.append(r.location); end.append(r.location + r.length); lastSpace = true }
            return
        }
        lastSpace = false
        for u in folded.utf16 { units.append(u); origin.append(r.location); end.append(r.location + r.length) }
    }
    while units.last == 0x20 { units.removeLast(); origin.removeLast(); end.removeLast() }
    return (units, origin, end)
}

private func find(_ needle: [UInt16], in hay: [UInt16]) -> Int? {
    guard !needle.isEmpty, needle.count <= hay.count else { return nil }
    var i = 0
    while i + needle.count <= hay.count {
        if hay[i] == needle[0], Array(hay[i..<(i + needle.count)]) == needle { return i }
        i += 1
    }
    return nil
}

/// Where a finding's reference points. The scene is found by its number (then by its heading); the quote is
/// searched in the scene as written, then without case, accents, curly quotes and spacing differences, then
/// by its first words. Nothing found: the scene's first line.
public func locate(reference: FindingReference, scenes: [SceneSpan], text: NSString) -> LocatedReference? {
    let scene =
        scenes.first { $0.number == reference.sceneNumber }
        ?? scenes.first { foldedEquals($0.heading, reference.heading) }
    guard let scene else { return nil }
    var lineStart = 0, lineEnd = 0, contentsEnd = 0
    text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: min(scene.range.location, text.length), length: 0))
    let fallback = LocatedReference(range: NSRange(location: lineStart, length: contentsEnd - lineStart), quoteFound: false)
    let quote = reference.quote.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !quote.isEmpty else { return fallback }
    // Exact first.
    let exact = text.range(of: quote, options: [], range: scene.range)
    if exact.location != NSNotFound { return LocatedReference(range: exact, quoteFound: true) }
    let hay = normalise(text, in: scene.range)
    func search(_ q: String) -> LocatedReference? {
        let needle = normalise(q as NSString, in: NSRange(location: 0, length: (q as NSString).length)).units
        guard let at = find(needle, in: hay.units) else { return nil }
        let start = hay.origin[at]
        let stop = hay.end[at + needle.count - 1]
        return LocatedReference(range: NSRange(location: start, length: stop - start), quoteFound: true)
    }
    if let hit = search(quote) { return hit }
    // A quote the model shortened or ended with an ellipsis: its leading words.
    let head = quote.components(separatedBy: "…").first.flatMap { $0.components(separatedBy: "...").first } ?? quote
    let words = head.split(whereSeparator: { $0.isWhitespace })
    if words.count >= 3, let hit = search(words.prefix(min(words.count, 8)).joined(separator: " ")) { return hit }
    return fallback
}
