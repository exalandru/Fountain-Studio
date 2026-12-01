import FountainCore
import Foundation

/// Which sheet a place in the script names (plan step 5, P8). Pure: the text of one line, a position in it, what kind of
/// line it is, and the bible. Nothing here is stored (I4) and nothing is guessed beyond these rules:
///
///  * a character cue names the character of the cue: the name without its extensions (`(V.O.)`, `(CONT'D)`) and without
///    the dual-dialogue `^` (`splitCharacter`, the lexer's and the analysis's normalisation), compared with the names and
///    aliases of the character sheets, case and diacritics folded;
///  * a scene heading names the location sheet of its location: the parse's location of the heading (`parseHeading`, the
///    heading itself when it has none, as the analysis titles a scene), compared like the Bible's location key
///    (`BibleModel.key`), folded;
///  * anywhere else the words around the position are matched against every sheet's name and aliases, WHOLE WORDS only
///    (case and diacritics folded, `foldDiacritics`, the folding of the Bible's search), the longest match wins; a name
///    inside another word ("MARAthon") never matches. A word is a run of letters and digits: an apostrophe ends it, so
///    "Mara's" names Mara.
/// Title page lines, notes, boneyard, sections, synopses, page breaks and blank lines name nothing.
public enum SheetMention {
    /// What the line is, as the lexer classified it.
    public enum Line: Equatable, Sendable {
        /// A character cue: the cue's text as written (extensions included).
        case cue(String)
        /// A scene heading: the heading's text (scene number and forcing dot removed, as the lexer gives it).
        case heading(String)
        /// Dialogue, action and the other lines of prose.
        case text
    }

    /// The id of the sheet that `column` (a UTF-16 position in `line`) names, or nil. The position is a boundary as a
    /// click gives it: it belongs to the word that contains it or ends exactly there.
    public static func sheet(in line: String, at column: Int, as kind: Line, bible: BibleFile) -> String? {
        switch kind {
        case .cue(let cue):
            let wanted = fold(splitCharacter(cue).name)
            guard !wanted.isEmpty else { return nil }
            return bible.entries.first { $0.kind == .character && covers($0, wanted) }?.id
        case .heading(let heading):
            let wanted = fold(BibleModel.key(location(ofHeading: heading)))
            guard !wanted.isEmpty else { return nil }
            return bible.entries.first { $0.kind == .location && covers($0, wanted) }?.id
        case .text:
            return bestMatch(in: line, at: column, bible: bible)?.id
        }
    }

    /// The same for a UTF-16 offset in a lexed script: the line is found in the lexed document (no parse, no analysis:
    /// the text on screen, even before the debounced analysis catches up).
    public static func sheet(at offset: Int, in lex: LexDocument, bible: BibleFile) -> String? {
        guard !bible.entries.isEmpty, let line = line(at: offset, in: lex) else { return nil }
        let column = min(max(offset - line.from, 0), (line.raw as NSString).length)
        switch line.kind {
        case .character:
            return sheet(in: line.raw, at: column, as: .cue(line.character ?? line.text), bible: bible)
        case .sceneHeading:
            return sheet(in: line.raw, at: column, as: .heading(line.text), bible: bible)
        case .action, .dialogue, .parenthetical, .lyrics, .transition, .centered:
            return sheet(in: line.raw, at: column, as: .text, bible: bible)
        case .empty, .boneyard, .note, .pageBreak, .section, .synopsis, .titlePageKey, .titlePageValue:
            return nil
        }
    }

    /// The UTF-16 range in the script of what `offset` names (where a popover is anchored, and what a ⌘-click must land
    /// on): the cue's words (extensions included: the whole cue names its character), the heading's words, or the matched
    /// words. Nil when nothing is named there.
    public static func range(at offset: Int, in lex: LexDocument, bible: BibleFile) -> NSRange? {
        guard sheet(at: offset, in: lex, bible: bible) != nil, let line = line(at: offset, in: lex) else { return nil }
        let column = min(max(offset - line.from, 0), (line.raw as NSString).length)
        switch line.kind {
        case .character, .sceneHeading:
            let words = tokens(line.raw)
            guard let first = words.first, let last = words.last else { return nil }
            return NSRange(location: line.from + first.range.location, length: NSMaxRange(last.range) - first.range.location)
        default:
            guard let hit = bestMatch(in: line.raw, at: column, bible: bible) else { return nil }
            return NSRange(location: line.from + hit.range.location, length: hit.range.length)
        }
    }

    /// The lexed line that contains `offset` (the last one starting at or before it, when the offset is inside it).
    public static func line(at offset: Int, in lex: LexDocument) -> LexedLine? {
        let lines = lex.lines
        var lo = 0, hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lines[mid].from <= offset { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let found = lines[lo - 1]
        return offset <= found.to ? found : nil
    }

    /// The location a heading names, as the analysis titles its scene (`ScriptAnalysis.sceneTitle`): the parse's location,
    /// or the whole heading when it has none.
    static func location(ofHeading heading: String) -> String {
        let clean = stripEmphasis(heading)
        let base = parseHeading(clean).location.trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? clean : base
    }

    // MARK: Words

    /// A word of a line: letters and digits, folded, with where it is.
    struct Token {
        var folded: String
        var range: NSRange
    }

    static func fold(_ s: String) -> String {
        foldDiacritics(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func covers(_ entry: BibleEntry, _ folded: String) -> Bool {
        ([entry.name] + entry.aliases).contains { fold(BibleModel.key($0)) == folded }
    }

    static func tokens(_ text: String) -> [Token] {
        let ns = text as NSString
        var out: [Token] = []
        var start: Int?
        func close(_ end: Int) {
            guard let s = start else { return }
            let range = NSRange(location: s, length: end - s)
            out.append(Token(folded: foldDiacritics(ns.substring(with: range)), range: range))
            start = nil
        }
        for i in 0..<ns.length {
            if isWordUnit(ns.character(at: i)) {
                if start == nil { start = i }
            } else {
                close(i)
            }
        }
        close(ns.length)
        return out
    }

    /// A word is made of letters, digits and the combining marks of a decomposed letter.
    private static func isWordUnit(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return true }  // a surrogate half: part of a letter outside the BMP
        return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
            || CharacterSet.nonBaseCharacters.contains(scalar)
    }

    /// Longest whole-word match of any sheet name or alias that covers the position: most words first, then most letters;
    /// equal matches keep the bible's order.
    private static func bestMatch(in line: String, at column: Int, bible: BibleFile) -> (id: String, range: NSRange)? {
        let words = tokens(line)
        guard !words.isEmpty,
            let hit = words.firstIndex(where: { $0.range.location <= column && column <= NSMaxRange($0.range) })
        else { return nil }
        var best: (words: Int, length: Int, id: String, range: NSRange)?
        for entry in bible.entries {
            for name in [entry.name] + entry.aliases {
                let parts = tokens(name).map(\.folded)
                guard !parts.isEmpty, parts.count <= words.count else { continue }
                // Every placement of the name that includes the word under the position.
                let lowest = max(0, hit - parts.count + 1), highest = min(hit, words.count - parts.count)
                guard lowest <= highest else { continue }
                for first in lowest...highest where (0..<parts.count).allSatisfy({ words[first + $0].folded == parts[$0] }) {
                    let length = parts.reduce(0) { $0 + $1.utf16.count }
                    if best == nil || (parts.count, length) > (best!.words, best!.length) {
                        let from = words[first].range.location
                        let range = NSRange(location: from, length: NSMaxRange(words[first + parts.count - 1].range) - from)
                        best = (parts.count, length, entry.id, range)
                    }
                }
            }
        }
        return best.map { ($0.id, $0.range) }
    }
}
