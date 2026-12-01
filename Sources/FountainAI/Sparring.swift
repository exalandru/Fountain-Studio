import FountainCore
import Foundation

// The sparring partner (plan step 9). ONE request per Run (a kind of one card), through `generateWithRepair` (one repair). The
// answer is JSON only; an item that is not one line is dropped by the parser (`parseSparringItems`), and every contradiction
// is checked with the ONE citation resolution (`UniverseVerification`, I-P7): an item left without a citation the scripts back
// is dropped and counted. What survives is a cache (`ideas.json`), never text for the script.

extension AiCommand {
    public static let sparring = "assistant.sparring"
}

/// What one run reads.
public struct SparringInput: Sendable {
    public var kind: SparringKind
    public var card: SparringCard
    /// The accepted facts of the card's sheets (used by contradictions only).
    public var facts: [SparringFact]
    /// The scripts' text now: the citations are resolved against it.
    public var scripts: [UniverseScriptText]
    /// `AssistantController.requestContext()` (I-P8).
    public var projectContext: String

    public init(kind: SparringKind, card: SparringCard, facts: [SparringFact], scripts: [UniverseScriptText], projectContext: String) {
        self.kind = kind
        self.card = card
        self.facts = facts
        self.scripts = scripts
        self.projectContext = projectContext
    }
}

public struct SparringResult: Equatable, Sendable {
    public var items: [SparringItem]
    /// Items dropped because they were not one line.
    public var tooLong: Int
    /// Contradictions dropped because no citation of theirs is in the scripts.
    public var uncited: Int
}

public enum Sparring {
    /// Runs one kind for one card. Throws on a failed or cancelled request (nothing is returned then).
    public static func run(
        _ input: SparringInput, completer: any AiCompleter, onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> SparringResult {
        let prompt = buildSparringPrompt(kind: input.kind, card: input.card, facts: input.facts)
        let answer = try await AssistantTasks.sparring(
            kind: input.kind, prompt: prompt, projectContext: input.projectContext, completer: completer, onEvent: onEvent)
        var result = SparringResult(items: [], tooLong: answer.tooLong, uncited: 0)
        guard input.kind == .contradictions else {
            result.items = answer.items.map { SparringItem(text: $0.text) }
            return result
        }
        // One claim per item (its text is its index), verified like every other citation of the app.
        let claims = answer.items.enumerated().map { UniverseClaim(text: String($0.offset), citations: $0.element.citations) }
        let verified = UniverseVerification.verify(UniverseAnswer(claims: claims, notFound: false), scripts: input.scripts)
        for claim in verified.claims {
            guard let index = Int(claim.text), answer.items.indices.contains(index) else { continue }
            let sources = claim.citations.prefix(20).map {
                SourceRef(script: $0.scriptPath, scene: limited($0.heading, 300), quote: limited($0.quote, 500))
            }
            result.items.append(SparringItem(text: answer.items[index].text, sources: Array(sources)))
        }
        result.uncited = answer.items.count - result.items.count
        return result
    }

    private static func limited(_ text: String, _ limit: Int) -> String {
        text.utf16.count <= limit ? text : String(decoding: Array(text.utf16.prefix(limit)), as: UTF16.self)
    }
}
