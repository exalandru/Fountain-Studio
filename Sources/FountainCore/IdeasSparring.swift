import Foundation

// The sparring partner of the Ideas view (plan step 9, P5): what the model is asked about ONE idea card, and how its JSON
// is read. It asks questions, checks the idea against the accepted canon, lists short options — and NEVER writes prose:
// the parser refuses an item that is not one line. Nothing here knows whether a citation is true: the task (FountainAI)
// resolves each one with `UniverseVerification` (I-P7). Nothing here writes anything.

/// The three independent runs of the sparring partner (each only on its own Run button, I7).
public enum SparringKind: String, Sendable, CaseIterable {
    case questions, contradictions, options
}

extension SparringEntry {
    /// The list of one kind.
    public func list(_ kind: SparringKind) -> SparringList {
        switch kind {
        case .questions: return questions
        case .contradictions: return contradictions
        case .options: return options
        }
    }

    public mutating func setList(_ list: SparringList, for kind: SparringKind) {
        switch kind {
        case .questions: questions = list
        case .contradictions: contradictions = list
        case .options: options = list
        }
    }
}

/// The most items of one list (the `ideas.json` cap).
public let maxSparringItems = 50

/// A result is STALE when its card was edited after the run started (derived from `updatedAt` and `analyzedAt`, no field).
/// No date = not run, which is not stale.
public func isSparringStale(_ list: SparringList, card: IdeaCard) -> Bool {
    guard let analyzedAt = list.analyzedAt else { return false }
    return card.updatedAt > analyzedAt
}

// MARK: Prompts

private let sparringBase = """
    You are the sparring partner of a screenwriter. You work on ONE idea card of their project; the project notes you are given help you understand it.
    You never write scenes, dialogue, summaries or prose. You only produce SHORT items: each one a single line of at most \(maxSparringItemLength) characters, with no line break.
    Answer in the language of the card.
    Answer with nothing but a valid JSON object of the form {"items":[{"text":"...","citations":[]}]}, no Markdown fences and no commentary.
    """

public func sparringSystemPrompt(_ kind: SparringKind) -> String {
    switch kind {
    case .questions:
        return sparringBase + """

            Task: ask three to five sharp questions that the idea raises and that the author should answer. Each item is one question. "citations" is always [].
            \(sparringAnchor)
            """
    case .contradictions:
        return sparringBase + """

            Task: check the idea against the accepted facts in <canon>. List only the contradictions between the idea and an accepted fact; each item is one line saying what contradicts what.
            Every item carries at least one citation, copied word for word from the source line of the contradicted fact in <canon>: {"script":"...","scene":"...","quote":"..."}. An item you cannot back with such a citation is not made.
            When nothing contradicts, answer {"items":[]}.
            """
    case .options:
        return sparringBase + """

            Task: list three to five directions the idea could take, each one a short line that names a choice, not a scene. "citations" is always [].
            \(sparringAnchor)
            """
    }
}

/// The defence against stock fiction for the two open runs (see `StockPatterns.swift`): anchored in the card, said
/// positively, with no stock word named (naming one primes it).
private let sparringAnchor = """
    Every item grows out of what is specific to this card and this project. Leave out the first idea any story of this kind would suggest: an item that would fit any other project is not made.
    """

public func sparringRepairInstruction(_ kind: SparringKind) -> String {
    """
    Your previous reply was not valid for this task.
    Return only a JSON object {"items":[{"text":"...","citations":[{"script":"...","scene":"...","quote":"..."}]}]} where every text is one line of at most \(maxSparringItemLength) characters.
    \(kind == .contradictions ? "Each citation is copied word for word from <canon>." : "\"citations\" is always [].")
    No Markdown fences and no commentary.
    """
}

/// The card as the model sees it.
public struct SparringCard: Equatable, Sendable {
    public var text: String
    public var kind: IdeaKind
    /// The names of the sheets the card is tagged with, in the card's order.
    public var sheetNames: [String]
    public var collection: String?

    public init(text: String, kind: IdeaKind, sheetNames: [String] = [], collection: String? = nil) {
        self.text = text
        self.kind = kind
        self.sheetNames = sheetNames
        self.collection = collection
    }
}

/// An accepted fact of a tagged sheet, with the sources a citation may be copied from.
public struct SparringFact: Equatable, Sendable {
    public var id: String
    public var sheet: String
    public var field: String
    public var text: String
    public var sources: [SourceRef]

    public init(id: String, sheet: String, field: String, text: String, sources: [SourceRef]) {
        self.id = id
        self.sheet = sheet
        self.field = field
        self.text = text
        self.sources = sources
    }
}

/// The accepted facts about the card's sheets, in the order they were accepted, cut to the assistant context's budget on a
/// fact boundary (the first one always goes in). A fact about a deleted sheet is left out.
public func sparringFacts(forSheets ids: [String], bible: BibleFile, canon: CanonFile) -> [SparringFact] {
    let wanted = Set(ids)
    let names = Dictionary(bible.entries.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    var out: [SparringFact] = []
    var length = 0
    for fact in canon.facts where wanted.contains(fact.sheet) {
        guard let sheet = names[fact.sheet] else { continue }
        let item = SparringFact(id: fact.id, sheet: sheet, field: fact.field, text: fact.text, sources: fact.sources)
        let size = item.text.utf16.count + item.sources.reduce(0) { $0 + $1.quote.utf16.count }
        if !out.isEmpty && length + size > maxBibleContextCharacters { break }
        out.append(item)
        length += size
    }
    return out
}

/// The user prompt: the card, then (for contradictions only) the facts with their sources.
public func buildSparringPrompt(kind: SparringKind, card: SparringCard, facts: [SparringFact]) -> String {
    var attributes = "kind=\"\(card.kind == .whatIf ? "what-if" : card.kind.rawValue)\""
    if !card.sheetNames.isEmpty { attributes += " sheets=\"\(card.sheetNames.joined(separator: ", "))\"" }
    if let collection = card.collection { attributes += " collection=\"\(collection)\"" }
    var prompt = "<idea \(attributes)>\n\(card.text.trimmingCharacters(in: .whitespacesAndNewlines))\n</idea>"
    if kind == .contradictions {
        var lines: [String] = []
        for fact in facts {
            lines.append("[\(fact.id)] \(fact.sheet) · \(fact.field): \(fact.text)")
            for source in fact.sources {
                lines.append("  source: script=\"\(source.script)\" scene=\"\(source.scene)\" quote=\"\(source.quote)\"")
            }
        }
        prompt += "\n\n<canon>\n\(lines.joined(separator: "\n"))\n</canon>"
    }
    return prompt
}

// MARK: The model's answer

/// An item as the model wrote it (nothing verified yet).
public struct SparringRawItem: Equatable, Sendable {
    public var text: String
    public var citations: [UniverseCitation]
}

public struct SparringRawAnswer: Equatable, Sendable {
    public var items: [SparringRawItem]
    /// Items refused because they are not ONE line: over `maxSparringItemLength` units, or holding a line break.
    public var tooLong: Int
    /// Items that were not an object with a text.
    public var ignored: Int
}

/// Strict: a JSON object (fenced or not) with an `items` array. Prose, an array, any other object is nil (the caller repairs
/// once, then shows the error state). An item is kept when it is an object whose `text` is a non-empty string of ONE line
/// of at most `maxSparringItemLength` UTF-16 units; a longer one, or one holding a line break, is DROPPED (never cut) and
/// counted in `tooLong`. At most `maxSparringItems` are kept. A non-empty list in which nothing is an item at all is not the
/// shape (nil), so that it is repaired rather than shown as an empty result.
public func parseSparringItems(_ raw: String) -> SparringRawAnswer? {
    guard let parsed = try? JSONValue.parse(stripJSONFence(raw)), case .object = parsed,
        let list = Rec(parsed)["items"]?.arrayValue
    else { return nil }
    var out = SparringRawAnswer(items: [], tooLong: 0, ignored: 0)
    for value in list.prefix(200) {
        guard case .object = value, let text = Rec(value).string("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { out.ignored += 1; continue }
        if text.utf16.count > maxSparringItemLength || text.contains(where: \.isNewline) { out.tooLong += 1; continue }
        var citations: [UniverseCitation] = []
        for c in (Rec(value)["citations"]?.arrayValue ?? []).prefix(10) {
            guard case .object = c else { continue }
            let r = Rec(c)
            guard let script = r.string("script"), let scene = r.string("scene"), let quote = r.string("quote") else { continue }
            citations.append(UniverseCitation(script: jsPrefix(script, 500), scene: jsPrefix(scene, 300), quote: jsPrefix(quote, 500)))
        }
        if out.items.count < maxSparringItems { out.items.append(SparringRawItem(text: text, citations: citations)) }
    }
    if !list.isEmpty && out.items.isEmpty && out.tooLong == 0 { return nil }
    return out
}
