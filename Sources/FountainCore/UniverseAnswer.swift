import Foundation

// "Ask the universe" (plan step 7, D-D / D-E): the prompts and the strict parser of a structured answer. A claim is a
// sentence with the citations that back it (script path, scene heading, quote: D-F, never offsets). Nothing here knows
// whether a citation is true: `UniverseVerification` (FountainAI) resolves each one against the current text (I-P7).

/// One script of the project as the retrieval and the verification read it: where it is, what it is called, its text now.
public struct UniverseScriptText: Equatable, Sendable {
    /// Path below the project root (`ProjectMember.relativePath`).
    public var path: String
    /// File name without the extension.
    public var name: String
    public var text: String

    public init(path: String, name: String, text: String) {
        self.path = path
        self.name = name
        self.text = text
    }
}

/// A citation as the model wrote it.
public struct UniverseCitation: Equatable, Sendable {
    public var script: String
    public var scene: String
    public var quote: String

    public init(script: String, scene: String, quote: String) {
        self.script = script
        self.scene = scene
        self.quote = quote
    }
}

public struct UniverseClaim: Equatable, Sendable {
    public var text: String
    public var citations: [UniverseCitation]

    public init(text: String, citations: [UniverseCitation]) {
        self.text = text
        self.citations = citations
    }
}

/// The parsed answer, before verification.
public struct UniverseAnswer: Equatable, Sendable {
    public var claims: [UniverseClaim]
    /// The model says the passages do not answer (or not the whole question).
    public var notFound: Bool

    public init(claims: [UniverseClaim], notFound: Bool) {
        self.claims = claims
        self.notFound = notFound
    }
}

public let universeSystemPrompt = """
    You answer an author's question about their screenplay universe: several scripts and the project notes you are given.
    You answer only from the passages in <passages>. The project notes help you understand the passages but are not evidence.
    Every claim carries at least one citation: the script path and the scene heading exactly as they stand in the passage tag, and a short quote copied word for word from that passage. A claim you cannot back with a quote is not made.
    When the passages do not answer the question, or only part of it, say so with "notFound": true. Never guess.
    Answer in the language of the question. Quote the screenplay verbatim, in its own language, never translated.
    Answer with nothing but a valid JSON object of the form {"claims":[{"text":"...","citations":[{"script":"...","scene":"...","quote":"..."}]}],"notFound":false}, no Markdown fences and no commentary.
    """

public let universeRepairInstruction = """
    Your previous reply was not valid for this task.
    Return only a JSON object {"claims":[{"text":"...","citations":[{"script":"...","scene":"...","quote":"..."}]}],"notFound":false}.
    Each citation names the script path and the scene heading exactly as in the passage tag, and quotes the passage word for word.
    No Markdown fences and no commentary.
    """

/// `passages` are the passages' own blocks, each starting with its `[path · name · heading]` tag.
public func buildUniversePrompt(question: String, passages: [String]) -> String {
    """
    Question: \(question.trimmingCharacters(in: .whitespacesAndNewlines))

    <passages>
    \(passages.joined(separator: "\n\n"))
    </passages>
    """
}

/// Strict: a JSON object (fenced or not) with a `claims` array and/or a `notFound` boolean. Prose, an array, any other object
/// is nil (the caller repairs once, then shows the error state: a plain-text answer is never displayed as cited, D-E).
/// A claim without text and a citation without its three strings are left out.
public func parseUniverseAnswer(_ raw: String) -> UniverseAnswer? {
    guard let parsed = try? JSONValue.parse(stripJSONFence(raw)), case .object = parsed else { return nil }
    let root = Rec(parsed)
    let list = root["claims"]?.arrayValue
    let flag = root.bool("notFound")
    guard list != nil || flag != nil else { return nil }
    var claims: [UniverseClaim] = []
    for value in (list ?? []).prefix(50) {
        guard case .object = value else { continue }
        let item = Rec(value)
        guard let text = item.string("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
        var citations: [UniverseCitation] = []
        for c in (item["citations"]?.arrayValue ?? []).prefix(10) {
            guard case .object = c else { continue }
            let r = Rec(c)
            guard let script = r.string("script"), let scene = r.string("scene"), let quote = r.string("quote") else { continue }
            citations.append(UniverseCitation(script: jsPrefix(script, 500), scene: jsPrefix(scene, 300), quote: jsPrefix(quote, 500)))
        }
        claims.append(UniverseClaim(text: jsPrefix(text, 4_000), citations: citations))
    }
    return UniverseAnswer(claims: claims, notFound: flag ?? false)
}
