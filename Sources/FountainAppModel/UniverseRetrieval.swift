import FountainCore
import Foundation

/// Which scenes of the project answer a question (plan step 7, D-D): lexical + entities, zero dependency, no embeddings.
/// Pure and deterministic: the same question, scripts and bible give the same passages in the same order.
///
///  * A candidate passage is one scene of one member script: its heading and its text, cut at the scene's end (the next
///    heading). A scene longer than the budget is cut to it on a line boundary (the passage sent is a prefix of the scene).
///  * Lexical score: the question's words, case and diacritics folded (`foldDiacritics`, the folding of `SheetMention`), a word
///    being a run of letters and digits (an apostrophe ends it), minus the stop words below. A scene scores, per distinct
///    question word it contains as a WHOLE word, `idf × tf·2.2 / (tf + 1.2)` (BM25 without length normalisation; `idf` =
///    `ln(1 + scenes / scenes holding the word)`). A word inside another word never matches.
///  * Entity boost: a sheet (any kind) whose name or alias is in the question as whole words (same folding) adds `entityBoost`
///    to every scene, of any script, that contains that name or alias as whole words. One boost per sheet.
///  * A scene with a zero score is not a candidate. Order: score, then the script's place in the membership, then the scene's
///    place in its script. Passages are taken in that order until the next one would pass `maxBibleContextCharacters` (the
///    assistant context's budget, AI.swift); the first always goes in.
public enum UniverseRetrieval {
    /// Added once per sheet named in the question to each scene that names it: more than a few matching words weigh.
    public static let entityBoost = 6.0

    /// English and French function words that say nothing about WHICH scenes to read (folded, so without accents).
    /// A fixed list, on purpose: a word kept here is a word that could not discriminate.
    public static let stopWords: Set<String> = Set(
        """
        a about after all also am an and any are as at be been before but by can could did do does for from had has have he her \
        here hers him his how i if in into is it its just me more most my no nor not of on once only or our out over she so \
        some such than that the their them then there these they this those to too under up us was we were what when where \
        which while who whom whose why will with would you your
        au aux avec ce ces cet cette dans de des du elle elles en es est et il ils je la le les leur leurs lui ma mais me \
        mes moi mon ne ni nos notre nous on ou par pas pour qu que quel quelle quelles quels qui sa se ses si son sont sur \
        ta te tes toi ton tu un une vos votre vous y ete etait etre avoir fait ont suis sommes sont quoi quand comment donc \
        car
        """.split(whereSeparator: { $0.isWhitespace }).map { foldDiacritics(String($0)) })

    /// One scene: where it is and what it says.
    public struct SceneText: Equatable, Sendable {
        public var scriptPath: String
        public var scriptName: String
        public var number: String
        public var heading: String
        /// Heading line included; cut to the budget.
        public var text: String
    }

    /// A scene that answered, with why.
    public struct Passage: Equatable, Sendable, Identifiable {
        public var scene: SceneText
        public var score: Double
        public var id: String { scene.scriptPath + "#" + scene.number + "@" + scene.heading }

        /// The tag a model reads and cites by, and the way the card lists what was sent.
        public var label: String { "[\(scene.scriptPath) · \(scene.scriptName) · \(scene.heading)]" }
        /// The block sent: tag, then the scene.
        public var block: String { label + "\n" + scene.text }
    }

    /// The words of `text` worth searching for: folded, distinct, in order of appearance, stop words and one-letter words out.
    public static func terms(of text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for token in words(text) where token.count > 1 && !stopWords.contains(token) {
            if seen.insert(token).inserted { out.append(token) }
        }
        return out
    }

    static func words(_ text: String) -> [String] { SheetMention.tokens(text).map(\.folded) }

    /// The ids' names and aliases found in the question as whole words: each is the word list of one name.
    static func namedSheets(in question: String, bible: BibleFile) -> [[[String]]] {
        let hay = words(question)
        guard !hay.isEmpty else { return [] }
        var out: [[[String]]] = []
        for entry in bible.entries {
            let names = ([entry.name] + entry.aliases).map(words).filter { !$0.isEmpty }
            let hit = names.filter { contains(hay, $0) }
            if !hit.isEmpty { out.append(hit) }
        }
        return out
    }

    /// `needle` as consecutive whole words of `hay`.
    static func contains(_ hay: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= hay.count else { return false }
        for start in 0...(hay.count - needle.count) where Array(hay[start..<(start + needle.count)]) == needle { return true }
        return false
    }

    /// The scenes of the scripts, in membership order then scene order.
    public static func scenes(of scripts: [UniverseScriptText], budget: Int = maxBibleContextCharacters) -> [SceneText] {
        var out: [SceneText] = []
        for script in scripts {
            let ns = script.text as NSString
            let parsed = parseScreenplay(script.text).scenes
            for (i, scene) in parsed.enumerated() {
                let end = min(i + 1 < parsed.count ? parsed[i + 1].range.from : scene.range.to, ns.length)
                let from = min(scene.range.from, end)
                let text = ns.substring(with: NSRange(location: from, length: end - from)).trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(SceneText(scriptPath: script.path, scriptName: script.name, number: scene.number, heading: scene.heading, text: cut(text, to: budget)))
            }
        }
        return out
    }

    /// `text` up to `budget` UTF-16 units, on the last line break that fits (the whole first line when it alone is longer).
    static func cut(_ text: String, to budget: Int) -> String {
        guard text.utf16.count > budget else { return text }
        let ns = text as NSString
        let head = ns.substring(to: budget) as NSString
        let lastBreak = head.range(of: "\n", options: .backwards)
        let kept = lastBreak.location != NSNotFound && lastBreak.location > 0 ? head.substring(to: lastBreak.location) : head as String
        return kept.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The passages to send for `question`, best first, within `budget` characters.
    public static func rank(
        question: String, scripts: [UniverseScriptText], bible: BibleFile, budget: Int = maxBibleContextCharacters
    ) -> [Passage] {
        let queryTerms = terms(of: question)
        let named = namedSheets(in: question, bible: bible)
        guard !queryTerms.isEmpty || !named.isEmpty else { return [] }
        let all = scenes(of: scripts, budget: budget)
        guard !all.isEmpty else { return [] }
        let tokens = all.map { words($0.heading + "\n" + $0.text) }
        // Document frequency of each question word.
        var df: [String: Int] = [:]
        for term in queryTerms { df[term] = tokens.filter { $0.contains(term) }.count }
        var scored: [(order: Int, passage: Passage)] = []
        for (i, scene) in all.enumerated() {
            var score = 0.0
            var counts: [String: Int] = [:]
            for token in tokens[i] { counts[token, default: 0] += 1 }
            for term in queryTerms {
                guard let tf = counts[term], tf > 0, let n = df[term], n > 0 else { continue }
                let idf = log(1 + Double(all.count) / Double(n))
                score += idf * (Double(tf) * 2.2) / (Double(tf) + 1.2)
            }
            for sheet in named where sheet.contains(where: { contains(tokens[i], $0) }) { score += entityBoost }
            if score > 0 { scored.append((i, Passage(scene: scene, score: score))) }
        }
        // `order` is the membership then scene order: `all` was built in that order.
        scored.sort { a, b in a.passage.score != b.passage.score ? a.passage.score > b.passage.score : a.order < b.order }
        var taken: [Passage] = []
        var length = 0
        for item in scored {
            let size = item.passage.block.utf16.count
            if !taken.isEmpty && length + size > budget { break }
            taken.append(item.passage)
            length += size + 2
        }
        return taken
    }
}
