import Foundation

// Defences against the stock choices models fall back on when they invent fiction. Asked for a name or a story, current
// models collapse onto a short list that published and amateur fiction barely uses (Elias, Mara, Elara; the lighthouse
// keeper, the clockmaker): "Elias in the Lighthouse, Again? Diagnosing Low Diversity in LLM Stories", arXiv 2605.26492.
// A prompt that forbids those words by name primes them and moves the model to the next stock pick, so the defence is
// in code: a filter on what comes back, and a spread drawn at random that the model has to follow. The TypeScript-parity
// constants (`characterNamesSystemPrompt`, `buildCharacterNamesPrompt`) are untouched; the task appends the spread.

/// The first names that recur across machine-written stories far beyond their rate in published fiction (the paper's
/// core and second-tier names, appendix B), folded (lowercase, no diacritics).
public let stockGeneratedFirstNames: Set<String> = [
    "elias", "mara", "elara", "marcus", "thomas", "lila", "clara", "sarah", "maya", "elian", "mira",
]

/// Lowercase, diacritics removed: "ÉLIAS" and "elias" are the same name.
func foldedName(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
}

/// The first word of a name ("MARA QUINN" -> "mara", "Jean-Luc Picard" -> "jean-luc"), folded.
func foldedFirstName(_ name: String) -> String {
    foldedName(name.trimmingCharacters(in: .whitespacesAndNewlines)).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
}

/// The suggestions left once the stock names are dropped, and the names the script already uses (the current one
/// included): a suggestion goes when its first name is a stock name, or is the first name of a character in use.
/// Order is kept. A compound first name is checked whole and by part ("Mara-Lou" goes, "Marabel" stays).
public func dropStockAndUsedNames(_ suggestions: [String], existingNames: [String], currentName: String) -> [String] {
    let used = Set((existingNames + [currentName]).map(foldedFirstName).filter { !$0.isEmpty })
    return suggestions.filter { suggestion in
        let first = foldedFirstName(suggestion)
        if first.isEmpty || used.contains(first) || stockGeneratedFirstNames.contains(first) { return false }
        return !first.split(separator: "-").contains { stockGeneratedFirstNames.contains(String($0)) }
    }
}

/// Initials a spread may ask for: frequent as name initials in the Latin-script languages, so that the constraint is
/// never absurd (no Q, U, X, Y, Z).
public let nameSpreadInitialPool: [Character] = Array("ABCDEFGHIJKLMNOPRSTVW")

/// Three distinct initials, drawn at random for each request.
public func drawNameSpreadInitials<G: RandomNumberGenerator>(using generator: inout G) -> [Character] {
    Array(nameSpreadInitialPool.shuffled(using: &generator).prefix(3))
}

public func drawNameSpreadInitials() -> [Character] {
    var generator = SystemRandomNumberGenerator()
    return drawNameSpreadInitials(using: &generator)
}

/// What the names task appends to its user prompt: a spread the model did not choose, and the anchor in the scene.
public func buildNameSpreadInstruction(initials: [Character]) -> String {
    let letters = initials.map(String.init).joined(separator: ", ")
    return """
        Spread the names: no two share a first name, their initials and lengths vary, and at least three of them begin with \
        one of these letters: \(letters) (as far as the language and writing system of the screenplay allow).
        Draw each name from the specific place, period, milieu and family of this character, not from the names you would \
        reach for in any story: a name that could belong to any tale is the wrong one.
        """
}
