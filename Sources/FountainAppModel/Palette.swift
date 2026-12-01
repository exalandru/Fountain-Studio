import FountainCore
import Foundation

public enum PaletteKind: String, Sendable, CaseIterable {
    case scene, character, command, assistant
    public var titleKey: String { "palette.group." + rawValue }
}

public enum PaletteAction: Sendable, Equatable {
    case goTo(offset: Int)
    case run(AppCommand)
    /// The fallback row: ask the universe this question (plan step 7). Runs only when the author chooses the row.
    case ask(String)
    case none
}

public struct PaletteItem: Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: PaletteKind
    public var title: String
    public var detail: String
    public var shortcut: String?
    public var colour: SceneColourKind?
    public var action: PaletteAction
    public var enabled = true
    /// UTF-16 ranges of `title` matched by the query (drawn in the accent colour).
    public var matched: [Range<Int>] = []
}

public struct PaletteSection: Sendable, Equatable, Identifiable {
    public var kind: PaletteKind
    public var items: [PaletteItem]
    public var id: String { kind.rawValue }
}

/// Ranking of the command palette: pure, so the filter is tested without a window.
public enum PaletteEngine {
    /// Rows per group, as the mockup (a handful, not a scroll of everything).
    public static let sceneLimit = 5, characterLimit = 4, commandLimit = 6

    /// Subsequence match, accents and case ignored. Higher is better; nil when the query does not match.
    /// `ranges` are UTF-16 ranges of `text` (folded text has the same length per character here).
    public static func match(_ query: String, in text: String) -> (score: Int, ranges: [Range<Int>])? {
        let q = Array(fold(query).unicodeScalars.filter { !$0.properties.isWhitespace })
        if q.isEmpty { return (0, []) }
        // Fold per character so offsets stay those of the original.
        let chars = Array(text)
        var folded: [[Unicode.Scalar]] = chars.map { Array(fold(String($0)).unicodeScalars) }
        for i in folded.indices where folded[i].isEmpty { folded[i] = [" "] }
        // Greedy from the left with a word-start preference: try the best of a contiguous substring, else subsequence.
        let flat = folded.flatMap { $0 }
        if let r = findSubstring(q, in: flat) {
            let starts = r == 0 || flat[r - 1] == " " || flat[r - 1] == "-"
            let score = 1000 + (r == 0 ? 400 : starts ? 250 : 0) - r - max(0, flat.count - q.count)
            return (score, utf16Ranges(chars: chars, folded: folded, flatFrom: r, flatCount: q.count))
        }
        var positions: [Int] = []
        var qi = 0
        for (i, s) in flat.enumerated() where qi < q.count && s == q[qi] {
            positions.append(i)
            qi += 1
        }
        guard qi == q.count else { return nil }
        var score = 300 - (positions.first ?? 0)
        for (n, p) in positions.enumerated() {
            if n > 0, p == positions[n - 1] + 1 { score += 25 }
            if p == 0 || flat[p - 1] == " " { score += 30 }
        }
        var ranges: [Range<Int>] = []
        for p in positions {
            ranges.append(contentsOf: utf16Ranges(chars: chars, folded: folded, flatFrom: p, flatCount: 1))
        }
        return (score, merged(ranges))
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    private static func findSubstring(_ q: [Unicode.Scalar], in flat: [Unicode.Scalar]) -> Int? {
        guard q.count <= flat.count else { return nil }
        for i in 0...(flat.count - q.count) where Array(flat[i..<(i + q.count)]) == q { return i }
        return nil
    }

    /// Maps a range of folded scalars back to the UTF-16 range of the characters that produced them.
    private static func utf16Ranges(chars: [Character], folded: [[Unicode.Scalar]], flatFrom: Int, flatCount: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var flatPos = 0, u16 = 0
        for (i, ch) in chars.enumerated() {
            let n = folded[i].count
            let len = String(ch).utf16.count
            if flatPos + n > flatFrom && flatPos < flatFrom + flatCount { out.append(u16..<(u16 + len)) }
            flatPos += n
            u16 += len
        }
        return merged(out)
    }

    private static func merged(_ r: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for x in r.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let l = out.last, l.upperBound >= x.lowerBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, x.upperBound) } else { out.append(x) }
        }
        return out
    }

    /// The palette content for `query`: groups in the mockup's order, empty groups dropped. `canAsk`: the script belongs to a
    /// project (the "Ask the universe" row).
    /// An empty query lists the first commands and the scenes.
    public static func sections(
        query: String, scenes: [OutlineScene], characters: [OutlineCharacter],
        commands: [AppCommand] = AppCommand.palette, enabled: (AppCommand) -> Bool = { _ in true }, canAsk: Bool = false
    ) -> [PaletteSection] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var sceneItems: [(Int, PaletteItem)] = []
        for s in scenes {
            let label = s.number + " · " + s.title
            // The label is fuzzy; the raw heading (INT. / EXT., time of day) only by substring, never by scattered letters.
            guard let m = match(trimmed, in: label)
                ?? (foldedIncludes(s.heading, trimmed) ? (100, [Range<Int>]()) : nil)
            else { continue }
            let detail = [s.intExtLabel, s.timeLabel.lowercased(), Loc.format("palette.page", s.page)].filter { !$0.isEmpty }.joined(separator: " · ")
            sceneItems.append((m.score, PaletteItem(
                id: "scene-" + s.id, kind: .scene, title: label, detail: detail, shortcut: nil, colour: s.colour,
                action: .goTo(offset: s.offset), matched: m.ranges)))
        }
        var characterItems: [(Int, PaletteItem)] = []
        for c in characters {
            guard let m = match(trimmed, in: c.name) else { continue }
            characterItems.append((m.score, PaletteItem(
                id: "character-" + c.name, kind: .character, title: c.name,
                detail: Loc.count("palette.character.scenes", c.scenes), shortcut: nil, colour: nil,
                action: .goTo(offset: c.firstOffset), matched: m.ranges)))
        }
        var commandItems: [(Int, PaletteItem)] = []
        for cmd in commands {
            let title = Loc.string(cmd.titleKey)
            guard let m = match(trimmed, in: title) else { continue }
            commandItems.append((m.score, PaletteItem(
                id: "command-" + cmd.titleKey, kind: .command, title: title, detail: "", shortcut: cmd.shortcut, colour: nil,
                action: .run(cmd), enabled: enabled(cmd), matched: m.ranges)))
        }
        func top(_ items: [(Int, PaletteItem)], _ limit: Int) -> [PaletteItem] {
            // Stable: equal scores keep their script / menu order.
            let ranked = items.enumerated().sorted { ($1.element.0, $0.offset) < ($0.element.0, $1.offset) }
            return ranked.prefix(limit).map(\.element.1)
        }
        var out: [PaletteSection] = []
        let s = top(sceneItems, sceneLimit), c = top(characterItems, characterLimit), k = top(commandItems, commandLimit)
        if !s.isEmpty { out.append(PaletteSection(kind: .scene, items: s)) }
        if !c.isEmpty { out.append(PaletteSection(kind: .character, items: c)) }
        if !k.isEmpty { out.append(PaletteSection(kind: .command, items: k)) }
        // When no command matches, the palette offers to ask the universe (plan step 7): a project member only (a loose
        // script has no universe). The row only names the question; nothing is sent until the author chooses it.
        if !trimmed.isEmpty, canAsk, commandItems.isEmpty {
            out.append(PaletteSection(kind: .assistant, items: [PaletteItem(
                id: "assistant-ask", kind: .assistant, title: Loc.format("palette.assistant.ask", trimmed),
                detail: "", shortcut: nil, colour: nil, action: .ask(trimmed), enabled: true)]))
        }
        return out
    }
}
