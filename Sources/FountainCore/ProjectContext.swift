import Foundation

// The ONE function that assembles what an assistant command is told about the project (plan step 6, I-P8): the
// Brief, the world, the sheets, the accepted canon and the idea cards, cut to the budget and filtered by the
// author's switches (`manifest.json` > `context`). Every request and the "What the assistant sees" panel call
// `ProjectContextBuilder.build` with the same inputs; nothing else in the app assembles project knowledge.

/// The parts of the context, in the order they are sent.
public enum ContextPartKey: String, Sendable, CaseIterable {
    case brief, world, sheets, canon, ideas
}

/// One part: a titled block of text and its size.
public struct ContextPart: Equatable, Sendable {
    public var key: ContextPartKey
    /// English title (the interface localizes it by `key`).
    public var title: String
    /// The exact text sent when the part is on; it starts with its `[Title]` line.
    public var text: String
    /// `approximateTokens(text)`: an ESTIMATE (3.5 code points per token), never a provider's count.
    public var tokenEstimate: Int
    /// The author's switch for this part. An off part is listed (the panel shows it) and is NOT in the assembled text.
    public var enabled: Bool

    public init(key: ContextPartKey, title: String, text: String, tokenEstimate: Int, enabled: Bool = true) {
        self.key = key
        self.title = title
        self.text = text
        self.tokenEstimate = tokenEstimate
        self.enabled = enabled
    }
}

/// What the builder returns.
public struct ProjectContext: Equatable, Sendable {
    /// The parts that have content, in sending order, switched off ones included (`enabled == false`). A part with
    /// nothing in it (no canon yet, no idea yet) is not here at all.
    public var parts: [ContextPart]
    /// The parts that are sent.
    public var included: [ContextPart] { parts.filter(\.enabled) }
    /// The assembled string: the included parts' texts separated by a blank line. Empty when nothing is sent.
    public var text: String { included.map(\.text).joined(separator: "\n\n") }
    /// Sum of the included parts' estimates.
    public var tokenEstimate: Int { included.reduce(0) { $0 + $1.tokenEstimate } }

    public init(parts: [ContextPart] = []) { self.parts = parts }
}

/// Everything the builder reads. All of it is the project's (nothing is read from a script's text: the names that make
/// a request relevant are found by the caller in the selection and the scene).
public struct ProjectContextInput: Sendable {
    public var manifest: ManifestFile
    public var world: WorldFile
    public var bible: BibleFile
    /// Accepted facts only (the proposals cache never reaches a model).
    public var canon: CanonFile
    public var ideas: IdeasFile
    /// The current script's path below the project root; its first folder is its collection.
    public var scriptPath: String?
    /// Names named in the request's selection and scene: the sheets they match (name or alias, folded) come first.
    public var relevantNames: [String]

    public init(
        manifest: ManifestFile = ManifestFile(), world: WorldFile = WorldFile(), bible: BibleFile = BibleFile(),
        canon: CanonFile = CanonFile(), ideas: IdeasFile = IdeasFile(), scriptPath: String? = nil, relevantNames: [String] = []
    ) {
        self.manifest = manifest
        self.world = world
        self.bible = bible
        self.canon = canon
        self.ideas = ideas
        self.scriptPath = scriptPath
        self.relevantNames = relevantNames
    }

    /// The collection of the script: its first folder, nil at the root of the project.
    public var collection: String? {
        guard let parts = scriptPath?.split(separator: "/"), parts.count > 1 else { return nil }
        return String(parts[0])
    }
}

public enum ProjectContextBuilder {
    /// Lower-cased, diacritics folded, whitespace collapsed: how names are compared here.
    static func fold(_ s: String) -> String { collapseSpaces(foldDiacritics(s)).lowercased() }

    public static func build(_ input: ProjectContextInput) -> ProjectContext {
        let switches = input.manifest.context
        let candidates: [(ContextPartKey, String, String?, Bool)] = [
            (.brief, "Brief", briefText(input), switches.brief),
            (.world, "World", worldText(input), switches.world),
            (.sheets, "Sheets", sheetsText(input), switches.sheets),
            (.canon, "Canon", canonText(input), switches.canon),
            (.ideas, "Ideas", ideasText(input), switches.ideas),
        ]
        var parts: [ContextPart] = []
        for (key, title, body, on) in candidates {
            guard let body, !body.isEmpty else { continue }
            let text = "[\(title)]\n" + body
            parts.append(ContextPart(key: key, title: title, text: text, tokenEstimate: approximateTokens(text), enabled: on))
        }
        return ProjectContext(parts: parts)
    }

    // MARK: Parts

    /// Logline, tone, themes, references, and the note of the CURRENT script's collection (no other collection's).
    static func briefText(_ input: ProjectContextInput) -> String? {
        let brief = input.manifest.brief
        var lines: [String] = []
        let logline = brief.logline.trimmingCharacters(in: .whitespacesAndNewlines)
        if !logline.isEmpty { lines.append("Logline: \(logline)") }
        if !brief.toneKeywords.isEmpty { lines.append("Tone: " + brief.toneKeywords.joined(separator: ", ")) }
        let themes = brief.themes.filter { !$0.title.isEmpty || !$0.text.isEmpty }
        if !themes.isEmpty {
            lines.append("Themes:")
            for t in themes { lines.append("- " + [t.title, t.text].filter { !$0.isEmpty }.joined(separator: ": ")) }
        }
        let references = brief.references.filter { !$0.title.isEmpty }
        if !references.isEmpty {
            lines.append("References:")
            for r in references {
                var line = "- " + r.title
                if !r.year.isEmpty { line += " (\(r.year))" }
                if !r.note.isEmpty { line += ": " + r.note }
                lines.append(line)
            }
        }
        if let collection = input.collection, let note = input.manifest.collections[collection] {
            let text = note.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty || !note.format.isEmpty {
                var line = "Collection \"\(collection)\""
                if !note.format.isEmpty { line += " (\(note.format))" }
                lines.append(text.isEmpty ? line : line + ": " + text)
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// The rules (numbered, in the author's order) then the chronology (story order); sheet ids resolved to names, a
    /// dangling id left out. Cut to the budget on an item boundary.
    static func worldText(_ input: ProjectContextInput) -> String? {
        var items: [String] = []
        var number = 0
        for rule in input.world.rules {
            let text = rule.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            number += 1
            items.append("Rule \(number): \(text)")
        }
        let names = Dictionary(input.bible.entries.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for event in input.world.events {
            let head = [event.label, event.title].filter { !$0.isEmpty }.joined(separator: " · ")
            let body = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !head.isEmpty || !body.isEmpty else { continue }
            var line = "Event: " + head
            if !body.isEmpty { line += (head.isEmpty ? "" : " — ") + body }
            let who = event.sheets.compactMap { names[$0] }
            if !who.isEmpty { line += " [" + who.joined(separator: ", ") + "]" }
            items.append(line)
        }
        return cut(items, separator: "\n")
    }

    /// Relevant sheets first (in the bible's order), then the others, cut to `maxBibleContextCharacters` on a sheet
    /// boundary: the first sheet goes in whatever its length (an empty context makes a model invent).
    static func sheetsText(_ input: ProjectContextInput) -> String? {
        let bible = input.bible
        let wanted = Set(input.relevantNames.map(fold).filter { !$0.isEmpty })
        func isRelevant(_ e: BibleEntry) -> Bool { !wanted.isDisjoint(with: ([e.name] + e.aliases).map(fold)) }
        let ordered = bible.entries.filter(isRelevant) + bible.entries.filter { !isRelevant($0) }
        let names = Dictionary(bible.entries.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let blocks = ordered.compactMap { sheetBlock($0, names: names) }
        return cut(blocks, separator: "\n\n")
    }

    static func sheetBlock(_ e: BibleEntry, names: [String: String]) -> String? {
        var head = "\(e.name) (\(e.kind.rawValue))"
        if !e.aliases.isEmpty { head += ", also called " + e.aliases.joined(separator: ", ") }
        var lines = [head]
        for field in e.kind.fields {
            let value = (e.fields[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { lines.append("\(field): \(value)") }
        }
        let relations = e.relations.compactMap { r -> String? in
            guard let other = names[r.target] else { return nil }
            let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "- \(other)" : "- \(other): \(text)"
        }
        if !relations.isEmpty { lines.append("relations:"); lines.append(contentsOf: relations) }
        // A sheet with only its name still tells the model the name exists.
        return lines.joined(separator: "\n")
    }

    /// The accepted facts, each with the sheet it is about (a fact about a deleted sheet is left out).
    static func canonText(_ input: ProjectContextInput) -> String? {
        let names = Dictionary(input.bible.entries.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let items = input.canon.facts.compactMap { fact -> String? in
            let text = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let name = names[fact.sheet] else { return nil }
            return "- \(name) · \(fact.field): \(text)"
        }
        return cut(items, separator: "\n")
    }

    /// The idea cards in the author's order.
    static func ideasText(_ input: ProjectContextInput) -> String? {
        let items = input.ideas.cards.sorted { $0.order < $1.order }.compactMap { card -> String? in
            let text = card.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : "- [\(card.kind.rawValue)] \(text)"
        }
        return cut(items, separator: "\n")
    }

    /// `items` joined, stopping before the one that would pass the budget (the first always goes in).
    static func cut(_ items: [String], separator: String, maxCharacters: Int = maxBibleContextCharacters) -> String? {
        var kept: [String] = []
        var length = 0
        for item in items {
            if !kept.isEmpty && length + item.utf16.count > maxCharacters { break }
            kept.append(item)
            length += item.utf16.count + separator.utf16.count
        }
        return kept.isEmpty ? nil : kept.joined(separator: separator)
    }

    // MARK: Into a request

    /// The way the context reaches a command's user message: a `<project>` block before the command's own prompt. An
    /// empty context adds nothing (a loose script, or every part off, sends exactly what it sent before).
    public static func wrap(_ context: String, around prompt: String) -> String {
        context.isEmpty ? prompt : "\(projectOpenTag)\n\(context)\n\(projectCloseTag)\n\n\(prompt)"
    }

    public static let projectOpenTag = "<project>"
    public static let projectCloseTag = "</project>"
}
