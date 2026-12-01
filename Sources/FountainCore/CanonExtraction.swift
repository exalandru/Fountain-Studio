import CryptoKit
import Foundation

// Canon extraction (plan step 8): what the model is asked, how its JSON is read, how a proposal is recognised again.
// Nothing here knows whether a quote is true: the extraction task (FountainAI) resolves each one with the locator of
// `UniverseVerification` (I-P7). Nothing here writes anything: an accepted fact lives only in `canon.json` (I-P3).

// MARK: Prompts

public let canonSystemPrompt = """
    You read one script of a screenplay universe and list the facts about its characters, locations, objects and concepts that the text establishes.
    A fact is one short statement in the language of the script, about ONE sheet, that the text itself states or shows. Never infer, never invent, never take a fact from the notes.
    The project notes and the accepted facts you are given help you understand the script but are not evidence: every fact needs a quote copied word for word from the script text in <script>.
    For each fact give: "sheet" (the name of the character, location, object or concept as the script writes it), "field" (one of \(canonFieldKeys.joined(separator: ", ")); use "fact" when no other key fits), "statement", "quote" (word for word from the script text, short), "scene" (the scene heading exactly as it stands in the script) and "conflictsWith".
    "conflictsWith" is the id of ONE accepted fact (the ids in <accepted>) that the new statement contradicts, otherwise null. Do not repeat an accepted fact.
    Answer with nothing but a valid JSON object of the form {"facts":[{"sheet":"...","field":"...","statement":"...","quote":"...","scene":"...","conflictsWith":null}]}, no Markdown fences and no commentary. An empty list is {"facts":[]}.
    """

public let canonRepairInstruction = """
    Your previous reply was not valid for this task.
    Return only a JSON object {"facts":[{"sheet":"...","field":"...","statement":"...","quote":"...","scene":"...","conflictsWith":null}]}.
    Each quote is copied word for word from the script text and each scene is a heading exactly as in the script.
    No Markdown fences and no commentary.
    """

/// One accepted fact as the model sees it: its id (so that it can name it in `conflictsWith`), the sheet, the field, the text.
public struct CanonPromptFact: Equatable, Sendable {
    public var id: String
    public var sheet: String
    public var field: String
    public var text: String

    public init(id: String, sheet: String, field: String, text: String) {
        self.id = id
        self.sheet = sheet
        self.field = field
        self.text = text
    }
}

/// The user prompt of ONE chunk: the accepted facts of the sheets the chunk names, then the chunk's text labelled with its
/// script path and the headings of its scenes.
public func buildCanonPrompt(scriptPath: String, headings: [String], text: String, accepted: [CanonPromptFact]) -> String {
    let facts = accepted.map { "[\($0.id)] \($0.sheet) · \($0.field): \($0.text)" }.joined(separator: "\n")
    return """
        <accepted>
        \(facts)
        </accepted>

        <script path="\(scriptPath)">
        Scenes: \(headings.joined(separator: " | "))

        \(text)
        </script>
        """
}

// MARK: The model's answer

/// A fact as the model wrote it (nothing verified yet).
public struct CanonRawFact: Equatable, Sendable {
    public var sheet: String
    /// One of `canonFieldKeys` (normalised to the key's own spelling).
    public var field: String
    public var statement: String
    public var quote: String
    public var scene: String
    public var conflictsWith: String?
}

/// What a reply holds.
public struct CanonRawAnswer: Equatable, Sendable {
    public var facts: [CanonRawFact]
    /// Items left out: not objects, a missing string, an empty one, or a field that is no key of any kind.
    public var ignored: Int

    public init(facts: [CanonRawFact], ignored: Int) {
        self.facts = facts
        self.ignored = ignored
    }
}

/// Strict: a JSON object (fenced or not) with a `facts` array. Prose, an array, any other object is nil (the caller repairs
/// once, then reports a failure). An item is kept when `sheet`, `statement`, `quote` and `scene` are non-empty strings and
/// `field` is one of `canonFieldKeys` (case and spaces around it are forgiven); the others are counted in `ignored`.
public func parseCanonFacts(_ raw: String) -> CanonRawAnswer? {
    guard let parsed = try? JSONValue.parse(stripJSONFence(raw)), case .object = parsed,
        let list = Rec(parsed)["facts"]?.arrayValue
    else { return nil }
    var out = CanonRawAnswer(facts: [], ignored: 0)
    for value in list.prefix(200) {
        guard case .object = value else { out.ignored += 1; continue }
        let item = Rec(value)
        func text(_ key: String) -> String? {
            item.string(key).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let sheet = text("sheet"), let statement = text("statement"), let quote = text("quote"), let scene = text("scene"),
            let field = text("field")?.lowercased(), let key = canonFieldKeys.first(where: { $0 == field })
        else { out.ignored += 1; continue }
        let conflict = item.string("conflictsWith").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        out.facts.append(
            CanonRawFact(
                sheet: sanitizeBibleName(sheet), field: key, statement: statement, quote: jsPrefix(quote, ProjectLimit.quote),
                scene: jsPrefix(scene, ProjectLimit.scene),
                conflictsWith: conflict.flatMap { isCompanionId($0) ? $0 : nil }))
    }
    return out
}

// MARK: Recognising a proposal again

public enum CanonKey {
    /// Lower case, diacritics folded, white space collapsed: how names and statements are compared here.
    public static func fold(_ text: String) -> String {
        foldDiacritics(text).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A statement as compared: folded, and without the sentence punctuation at its end (`. ! ? …`), so that "Jonas repairs
    /// radios." and "jonas repairs radios" are the same fact.
    public static func normalisedStatement(_ text: String) -> String {
        var folded = fold(text)
        while let last = folded.last, ".!?…".contains(last) { folded.removeLast() }
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `proposals.rejected` entry, and the key accepted facts are compared by: the 64 hex characters of the SHA-256 of
    /// `folded(sheetName) | field | normalisedStatement`, UTF-8.
    public static func key(sheetName: String, field: String, statement: String) -> String {
        let material = fold(sheetName) + "|" + field + "|" + normalisedStatement(statement)
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The key of a proposal: the sheet it resolves to is named by the SHEET (an alias and the name give the same key).
    public static func key(of proposal: CanonProposal, in bible: BibleFile) -> String {
        key(sheetName: resolveCanonSheet(named: proposal.sheetName, field: proposal.field, in: bible)?.name ?? proposal.sheetName,
            field: proposal.field, statement: proposal.text)
    }

    /// The key of an accepted fact; nil when its sheet no longer exists (nothing to compare it by).
    public static func key(of fact: CanonFact, in bible: BibleFile) -> String? {
        bible.entries.first { $0.id == fact.sheet }.map { key(sheetName: $0.name, field: fact.field, statement: fact.text) }
    }
}

/// The sheet a proposal is about: the one whose name or alias is `name` (case, accents and spacing folded). When several
/// sheets have that name, the one whose kind has the field is preferred. Nil = nobody in the bible has that name.
public func resolveCanonSheet(named name: String, field: String, in bible: BibleFile) -> BibleEntry? {
    let wanted = CanonKey.fold(name)
    guard !wanted.isEmpty else { return nil }
    let matches = bible.entries.filter { entry in ([entry.name] + entry.aliases).contains { CanonKey.fold($0) == wanted } }
    return matches.first { $0.kind.fields.contains(field) } ?? matches.first
}

/// The kind a new sheet should be offered with when a proposal has no sheet yet: the only kind that has the field, nil when
/// several have it (or the field is `fact`).
public func canonKind(forField field: String) -> BibleEntryKind? {
    let kinds = BibleEntryKind.allCases.filter { $0.fields.contains(field) }
    return kinds.count == 1 ? kinds[0] : nil
}
