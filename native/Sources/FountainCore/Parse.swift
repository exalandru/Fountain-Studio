import Foundation

// Full AST from the source text. Port of src/shared/fountain/parse.ts: the only sanctioned
// entry point for a screenplay's structure (every consumer derives from this result, I4).

public func parseScreenplay(_ source: String) -> Screenplay {
    parseScreenplay(LexDocument(text: source))
}

/// Parses an already lexed document (no second lex).
public func parseScreenplay(_ document: LexDocument) -> Screenplay {
    let lines = document.lines
    let source = document.units
    var diagnostics: [Diagnostic] = []

    for annotation in document.annotations where annotation.unterminated {
        diagnostics.append(
            Diagnostic(
                severity: .warning,
                code: annotation.kind == .boneyard ? .unterminatedBoneyard : .unterminatedNote,
                params: nil, line: annotation.line, range: annotation.range))
    }

    let titlePage = collectTitlePage(lines)
    let elements = buildElements(lines, source)
    let (scenes, sections) = buildStructure(elements, source.count, &diagnostics)
    let characters = indexCharacters(elements, scenes)
    let locations = indexLocations(scenes)

    return Screenplay(
        source: document.text, titlePage: titlePage, elements: elements, scenes: scenes,
        sections: sections, characters: characters, locations: locations,
        annotations: document.annotations, diagnostics: diagnostics)
}

// MARK: Title page

private func collectTitlePage(_ lines: [LexedLine]) -> TitlePage {
    var fields = OrderedMap<[String]>()
    var lastKey: String?
    var lineCount = 0
    var to = 0

    for line in lines {
        if line.kind == .titlePageKey {
            let key = line.key ?? ""
            lastKey = key
            fields[key] = line.text.isEmpty ? [] : [line.text]
            lineCount = line.line + 1
            to = line.to
            continue
        }
        if line.kind == .titlePageValue, let key = lastKey {
            fields.modify(key) { $0.append(line.text) }
            lineCount = line.line + 1
            to = line.to
            continue
        }
        if line.kind == .empty, lastKey != nil { continue }
        break
    }

    return TitlePage(
        fields: fields,
        range: SourceRange(from: 0, to: fields.count > 0 ? to : 0),
        lineCount: fields.count > 0 ? lineCount : 0)
}

// MARK: Elements

private func isMergeable(_ kind: LineKind) -> Bool {
    kind == .action || kind == .dialogue || kind == .lyrics
}

private func buildElements(_ lines: [LexedLine], _ source: Units) -> [Element] {
    var elements: [Element] = []
    var currentSpeaker: String?
    var signatureOccurrences: [Units: Int] = [:]

    var i = 0
    while i < lines.count {
        defer { i += 1 }
        let line = lines[i]

        if line.kind == .empty || line.kind == .titlePageKey || line.kind == .titlePageValue {
            if line.kind == .empty { currentSpeaker = nil }
            continue
        }

        let kind = line.kind
        var group: [LexedLine] = [line]
        if isMergeable(kind) {
            while i + 1 < lines.count, lines[i + 1].kind == kind {
                group.append(lines[i + 1])
                i += 1
            }
        }

        let first = group[0]
        let last = group[group.count - 1]
        let elementKind = kind.elementKind!

        var textUnits = Units()
        for (k, l) in group.enumerated() {
            if k > 0 { textUnits.append(0x0A) }
            textUnits.append(contentsOf: l.text.utf16)
        }
        var signature = Units(kind.rawValue.utf16)
        signature.append(0)
        signature.append(contentsOf: textUnits)
        signature.append(0)
        if first.forced { signature.append(contentsOf: "forced".utf16) }
        let occurrence = signatureOccurrences[signature] ?? 0
        signatureOccurrences[signature] = occurrence + 1

        var element = Element(
            id: stableId("el", signature, occurrence),
            kind: elementKind,
            range: SourceRange(from: first.from, to: last.to),
            line: first.line,
            lineCount: last.line - first.line + 1,
            text: decode(textUnits),
            inline: inlineForGroup(group, source),
            forced: first.forced)

        switch kind {
        case .character:
            element.character = first.character
            element.extensions = first.extensions
            element.dual = first.dual ?? false
            currentSpeaker = first.character
        case .dialogue, .parenthetical:
            element.speaker = currentSpeaker
        case .section:
            element.depth = first.depth ?? 1
            currentSpeaker = nil
        case .sceneHeading:
            if let n = first.sceneNumber { element.sceneNumber = n }
            currentSpeaker = nil
        default:
            currentSpeaker = nil
        }
        elements.append(element)
    }
    return elements
}

/// Small deterministic FNV-1a identifier, stable when unrelated blocks are inserted.
private func stableId(_ prefix: String, _ signature: Units, _ occurrence: Int) -> String {
    var hash: UInt32 = 0x811c_9dc5
    func mix(_ u: UInt16) {
        hash ^= UInt32(u)
        hash = hash &* 0x0100_0193
    }
    for u in signature { mix(u) }
    mix(0)
    for u in String(occurrence).utf16 { mix(u) }
    return "\(prefix)-\(String(hash, radix: 36))"
}

/// Emphasis spans line by line, each with its absolute offset. A block's merged text cannot
/// be parsed in one go: removed markers and trimmed whitespace would shift every position.
private func inlineForGroup(_ group: [LexedLine], _ source: Units) -> [InlineSpan] {
    var spans: [InlineSpan] = []
    for (index, line) in group.enumerated() {
        if index > 0 {
            let previous = group[index - 1]
            spans.append(
                InlineSpan(
                    text: "\n", bold: false, italic: false, underline: false, from: previous.to,
                    to: previous.to + 1))
        }
        // `source` (not the masked text): when a note was masked out of the line the text may
        // not occur in it, and the offset falls back to the line start, as in the TS.
        let raw = Array(source[line.from..<min(line.to, source.count)])
        let textUnits = units(line.text)
        let at = indexOf(raw, textUnits)
        let offset = at == -1 ? line.from : line.from + at
        spans.append(contentsOf: parseInlineUnits(textUnits, offset: offset))
    }
    return spans
}

// MARK: Scenes and sections

private final class SectionBuilder {
    let id: String
    let depth: Int
    let title: String
    var synopsis: String?
    let line: Int
    var range: SourceRange
    var children: [SectionBuilder] = []
    var sceneIndexes: [Int] = []

    init(id: String, depth: Int, title: String, line: Int, range: SourceRange) {
        self.id = id
        self.depth = depth
        self.title = title
        self.line = line
        self.range = range
    }

    func build() -> SectionNode {
        SectionNode(
            id: id, depth: depth, title: title, synopsis: synopsis, line: line, range: range,
            children: children.map { $0.build() }, sceneIndexes: sceneIndexes)
    }
}

private func buildStructure(_ elements: [Element], _ sourceLength: Int, _ diagnostics: inout [Diagnostic])
    -> ([Scene], [SectionNode])
{
    var scenes: [Scene] = []
    var roots: [SectionBuilder] = []
    var stack: [SectionBuilder] = []
    var seenNumbers: [Units: Int] = [:]
    var current: Int?

    for element in elements {
        if element.kind == .section {
            current = nil
            let depth = element.depth ?? 1
            while let top = stack.last, top.depth >= depth { stack.removeLast() }

            let node = SectionBuilder(
                id: "sec-" + String(element.id.dropFirst(3)), depth: depth,
                title: stripEmphasis(element.text), line: element.line, range: element.range)
            if let parent = stack.last { parent.children.append(node) } else { roots.append(node) }
            stack.append(node)
            continue
        }

        if element.kind == .sceneHeading {
            let heading = stripEmphasis(element.text)
            let parsed = parseHeading(heading)
            let index = scenes.count + 1
            let declared = element.sceneNumber

            if let declared {
                let key = units(declared)
                if let previous = seenNumbers[key] {
                    diagnostics.append(
                        Diagnostic(
                            severity: .warning, code: .duplicateSceneNumber,
                            // Line numbers are 1-based for the reader, 0-based internally.
                            params: ["number": .string(declared), "line": .int(previous + 1)],
                            line: element.line, range: element.range))
                } else {
                    seenNumbers[key] = element.line
                }
            }

            scenes.append(
                Scene(
                    id: "sc-" + String(element.id.dropFirst(3)),
                    number: declared ?? String(index),
                    declaredNumber: declared,
                    index: index,
                    heading: heading,
                    intExt: parsed.intExt,
                    location: parsed.location,
                    timeOfDay: parsed.timeOfDay,
                    synopsis: nil,
                    sectionPath: stack.map(\.title),
                    elements: [element],
                    range: element.range,
                    line: element.line))
            stack.last?.sceneIndexes.append(scenes.count - 1)
            current = scenes.count - 1
            continue
        }

        if element.kind == .synopsis {
            let text = stripEmphasis(element.text)
            if let c = current, scenes[c].synopsis == nil {
                scenes[c].synopsis = text
            } else if let top = stack.last, current == nil, top.synopsis == nil {
                top.synopsis = text
            }
        }

        if let c = current {
            scenes[c].elements.append(element)
            scenes[c].range.to = element.range.to
        }
    }

    closeSectionRanges(roots, sourceLength)
    return (scenes, roots.map { $0.build() })
}

/// Extends each section to the start of the next one at the same level or shallower.
private func closeSectionRanges(_ nodes: [SectionBuilder], _ documentEnd: Int) {
    for (i, node) in nodes.enumerated() {
        node.range.to = i + 1 < nodes.count ? nodes[i + 1].range.from : documentEnd
        closeSectionRanges(node.children, node.range.to)
    }
}

public struct ParsedHeading: Sendable {
    public var intExt: IntExt?
    public var location: String
    public var timeOfDay: String?
}

private func isDash(_ u: UInt16) -> Bool { u == 0x2D || u == 0x2013 || u == 0x2014 }

/// Length of the prefix matched by one PREFIX_MAP regexp, or nil. Patterns (all `i`, no `u`):
///   0: ^INT\.?\/EXT\.?\b\.?   1: ^I\/E\b\.?   2: ^INT\b\.?   3: ^EXT\b\.?   4: ^EST\b\.?
private func prefixMatchLength(_ t: Units, _ pattern: Int) -> Int? {
    switch pattern {
    case 0:
        guard ciMatches(t, at: 0, "INT") else { return nil }
        var p = 3
        if p < t.count, t[p] == 0x2E { p += 1 }
        guard p < t.count, t[p] == 0x2F, ciMatches(t, at: p + 1, "EXT") else { return nil }
        p += 4
        if p < t.count, t[p] == 0x2E { return p + 1 }  // greedy dot, or backtracked dot: same length
        return isWordBoundary(t, p) ? p : nil
    default:
        let word = ["", "I/E", "INT", "EXT", "EST"][pattern]
        guard ciMatches(t, at: 0, word), isWordBoundary(t, 3) else { return nil }
        return t.count > 3 && t[3] == 0x2E ? 4 : 3
    }
}

private let prefixValues: [IntExt] = [.intExt, .intExt, .int, .ext, .est]

private let foldedTimes: [Units] = timesOfDay.map { units(foldDiacritics($0)) }

/// Splits a heading into prefix / location / time of day. The time of day is only recognised
/// when it matches a known term (see `timesOfDay`).
public func parseHeading(_ heading: String) -> ParsedHeading {
    var rest = jsTrim(units(heading))
    var intExt: IntExt?

    for pattern in 0..<5 {
        if let length = prefixMatchLength(rest, pattern) {
            intExt = prefixValues[pattern]
            rest = jsTrim(Array(rest[length...]))
            break
        }
    }

    // rest.split(/\s+[-–—]+\s+/)
    var segments: [Units] = []
    var last = 0
    var i = 0
    while i < rest.count {
        if isJSSpace(rest[i]) {
            var k = i
            while k < rest.count, isJSSpace(rest[k]) { k += 1 }
            var d = k
            while d < rest.count, isDash(rest[d]) { d += 1 }
            var e = d
            while e < rest.count, isJSSpace(rest[e]) { e += 1 }
            if d > k, e > d {
                segments.append(Array(rest[last..<i]))
                last = e
                i = e
            } else {
                i = k
            }
        } else {
            i += 1
        }
    }
    segments.append(Array(rest[last...]))

    if segments.count > 1 {
        let lastSegment = segments[segments.count - 1]
        let folded = units(foldDiacritics(decode(lastSegment)))
        let isTime = foldedTimes.contains { time in
            folded == time || containsBounded(folded, time)
        }
        if isTime {
            var location = Units()
            for (k, s) in segments.dropLast().enumerated() {
                if k > 0 { location.append(contentsOf: " - ".utf16) }
                location.append(contentsOf: s)
            }
            return ParsedHeading(
                intExt: intExt, location: decode(jsTrim(location)),
                timeOfDay: decode(jsTrim(lastSegment)))
        }
    }
    return ParsedHeading(intExt: intExt, location: decode(rest), timeOfDay: nil)
}

/// `new RegExp('\\b' + needle + '\\b').test(hay)`.
private func containsBounded(_ hay: Units, _ needle: Units) -> Bool {
    var from = 0
    while true {
        let at = indexOf(hay, needle, from: from)
        if at == -1 { return false }
        if isWordBoundary(hay, at), isWordBoundary(hay, at + needle.count) { return true }
        from = at + 1
    }
}

private let dayWords = ["JOUR", "DAY", "MATIN", "MORNING", "AUBE", "DAWN", "MIDI", "AFTERNOON", "APRES-MIDI"]
private let nightWords = ["NUIT", "NIGHT", "SOIR", "EVENING", "CREPUSCULE", "DUSK"]

public enum TimeClass: String, Sendable {
    case day
    case night
    case other
}

/// Classifies a time of day, for statistics and timeline colouring.
public func classifyTimeOfDay(_ timeOfDay: String?) -> TimeClass {
    guard let timeOfDay else { return .other }
    let folded = units(foldDiacritics(timeOfDay))
    if dayWords.contains(where: { containsBounded(folded, units($0)) }) { return .day }
    if nightWords.contains(where: { containsBounded(folded, units($0)) }) { return .night }
    return .other
}

// MARK: Character and location indexes

/// Index of the last scene starting at or before `offset`, or -1.
private func sceneIndexAt(_ scenes: [Scene], _ offset: Int) -> Int {
    var lo = 0
    var hi = scenes.count
    while lo < hi {
        let mid = (lo + hi) / 2
        if scenes[mid].range.from <= offset { lo = mid + 1 } else { hi = mid }
    }
    return lo - 1
}

private func indexCharacters(_ elements: [Element], _ scenes: [Scene]) -> OrderedMap<CharacterInfo> {
    var characters = OrderedMap<CharacterInfo>()

    for element in elements {
        if element.kind == .character {
            let name = decode(jsTrim(units(element.character ?? "")))
            if name.isEmpty { continue }
            if !characters.contains(name) {
                characters[name] = CharacterInfo(
                    name: name, speeches: 0, words: 0, cueLines: [], sceneIndexes: [])
            }
            let sceneIndex = sceneIndexAt(scenes, element.range.from)
            characters.modify(name) { info in
                info.speeches += 1
                info.cueLines.append(element.line)
                if sceneIndex >= 0, !info.sceneIndexes.contains(sceneIndex) {
                    info.sceneIndexes.append(sceneIndex)
                }
            }
            continue
        }

        if element.kind == .dialogue, let speaker = element.speaker, !speaker.isEmpty {
            let words = countWords(stripEmphasis(element.text))
            characters.modify(speaker) { $0.words += words }
        }
    }
    return characters
}

/// The screenplay's words, as a single definition shared by every consumer: runs of letters,
/// digits, apostrophes and hyphens (`/[\p{L}\p{N}'’-]+/gu`).
public func tokenizeWords(_ text: String) -> [String] {
    var words: [String] = []
    var current = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        let v = scalar.value
        if isLetterScalar(v) || isNumberScalar(v) || v == 0x27 || v == 0x2019 || v == 0x2D {
            current.append(scalar)
        } else if !current.isEmpty {
            words.append(String(current))
            current = String.UnicodeScalarView()
        }
    }
    if !current.isEmpty { words.append(String(current)) }
    return words
}

public func countWords(_ text: String) -> Int {
    var count = 0
    var inWord = false
    for scalar in text.unicodeScalars {
        let v = scalar.value
        let isWord = isLetterScalar(v) || isNumberScalar(v) || v == 0x27 || v == 0x2019 || v == 0x2D
        if isWord, !inWord { count += 1 }
        inWord = isWord
    }
    return count
}

private func indexLocations(_ scenes: [Scene]) -> OrderedMap<LocationInfo> {
    var locations = OrderedMap<LocationInfo>()

    for (i, scene) in scenes.enumerated() {
        // location.replace(/\s+/g, ' ').trim().toUpperCase()
        var collapsed = Units()
        var inSpace = false
        for u in scene.location.utf16 {
            if isJSSpace(u) {
                if !inSpace { collapsed.append(0x20) }
                inSpace = true
            } else {
                collapsed.append(u)
                inSpace = false
            }
        }
        let name = decode(jsUppercased(jsTrim(collapsed)))
        if name.isEmpty { continue }

        if !locations.contains(name) {
            locations[name] = LocationInfo(
                name: name, count: 0, mixed: false, intExt: [], lines: [], sceneIndexes: [])
        }
        locations.modify(name) { info in
            info.count += 1
            info.lines.append(scene.line)
            info.sceneIndexes.append(i)
            if let intExt = scene.intExt { info.intExt.insert(intExt) }
            info.mixed = info.intExt.contains(.int) && info.intExt.contains(.ext)
        }
    }
    return locations
}
