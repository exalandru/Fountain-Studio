import FountainCore
import Foundation

// Canon extraction (plan step 8). The scripts of the chosen scope are cut into chunks of scenes with the EXISTING
// `chunkScenes` (one script per chunk, so that a cited scene belongs to one script), each chunk is one request through
// `generateWithRepair`, and every fact the model returns is checked: its quote must be in the cited scene of that script
// (the locator of `UniverseVerification`, I-P7) or the fact is dropped and counted. What survives is a PROPOSAL; nothing here
// reaches `canon.json`'s facts (I-P3, I-P9). Sequential, cancelable, started only by the author's Run (I7).

extension AiCommand {
    public static let canon = "assistant.canon"
}

/// One request's worth of text: scenes of ONE script.
public struct CanonChunk: Equatable, Sendable {
    public var scriptPath: String
    public var headings: [String]
    /// The scenes' own text, joined by a blank line (what `chunkScenes` makes).
    public var text: String
}

/// What the extraction reads.
public struct CanonExtractionInput: Sendable {
    /// The scripts of the scope, with their text now.
    public var scripts: [UniverseScriptText]
    public var bible: BibleFile
    /// The facts the author accepted (their ids go to the model; they also dedupe the answer).
    public var accepted: [CanonFact]
    /// `proposals.rejected` of the canon: never proposed again.
    public var rejected: [String]
    /// The project context of the request (`AssistantController.requestContext()`, I-P8).
    public var projectContext: String

    public init(scripts: [UniverseScriptText], bible: BibleFile, accepted: [CanonFact], rejected: [String], projectContext: String) {
        self.scripts = scripts
        self.bible = bible
        self.accepted = accepted
        self.rejected = rejected
        self.projectContext = projectContext
    }
}

public struct CanonExtractionResult: Equatable, Sendable {
    /// Verified, new, de-duplicated proposals, in the order of the chunks.
    public var proposals: [CanonProposal]
    /// Facts whose quote the scripts do not hold.
    public var droppedQuotes: Int
    /// Items of the answers that were malformed or named no known field.
    public var ignored: Int
    /// Facts equal to an accepted one, a rejected one or an earlier proposal.
    public var duplicates: Int
    public var chunks: Int
}

public enum CanonExtractor {
    /// The chunks of `scripts`: per script the scenes' text (`UniverseVerification.sceneSpans`, as the analysis cuts them),
    /// grouped by `chunkScenes` with its default limit. A script with no scene heading has nothing a citation could name.
    public static func chunks(of scripts: [UniverseScriptText]) -> [CanonChunk] {
        var out: [CanonChunk] = []
        for script in scripts {
            let ns = script.text as NSString
            let spans = UniverseVerification.sceneSpans(of: script.text).filter { NSMaxRange($0.range) <= ns.length }
            var texts: [String] = []
            var headings: [String] = []
            for span in spans {
                let text = ns.substring(with: span.range).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { continue }
                texts.append(text)
                headings.append(span.heading)
            }
            // `chunkScenes` joins scenes with a blank line, in order; re-walk it to know which headings each chunk holds.
            var cursor = 0
            for chunk in chunkScenes(texts) {
                var held: [String] = []
                var rebuilt = ""
                while cursor < texts.count {
                    let candidate = rebuilt.isEmpty ? texts[cursor] : rebuilt + "\n\n" + texts[cursor]
                    guard chunk.hasPrefix(candidate) else { break }
                    rebuilt = candidate
                    held.append(headings[cursor])
                    cursor += 1
                    if rebuilt == chunk { break }
                }
                out.append(CanonChunk(scriptPath: script.path, headings: held, text: chunk))
            }
        }
        return out
    }

    /// The accepted facts about the sheets whose name or alias appears in `text` (whole words, folded), each with its id, in
    /// the order they were accepted, cut to the assistant context's budget.
    public static func acceptedFacts(namedIn text: String, bible: BibleFile, accepted: [CanonFact]) -> [CanonPromptFact] {
        let haystack = " " + words(text) + " "
        var named: Set<String> = []
        var names: [String: String] = [:]
        for entry in bible.entries {
            names[entry.id] = entry.name
            for name in [entry.name] + entry.aliases {
                let needle = words(name)
                if !needle.isEmpty, haystack.contains(" " + needle + " ") { named.insert(entry.id) }
            }
        }
        var out: [CanonPromptFact] = []
        var length = 0
        for fact in accepted where named.contains(fact.sheet) {
            guard let sheet = names[fact.sheet] else { continue }
            let item = CanonPromptFact(id: fact.id, sheet: sheet, field: fact.field, text: fact.text)
            if !out.isEmpty && length + item.text.utf16.count > maxBibleContextCharacters { break }
            out.append(item)
            length += item.text.utf16.count
        }
        return out
    }

    /// Letters and digits folded, everything else one space.
    private static func words(_ text: String) -> String {
        let folded = CanonKey.fold(text)
        return folded.map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Resolves quotes against the scripts with the ONE citation resolution (`UniverseVerification.verify`): the result at
    /// index i is the citation found for `citations[i]`, nil when the scripts do not back it.
    public static func resolve(_ citations: [UniverseCitation], in scripts: [UniverseScriptText]) -> [VerifiedCitation?] {
        let claims = citations.enumerated().map { UniverseClaim(text: String($0.offset), citations: [$0.element]) }
        let kept = UniverseVerification.verify(UniverseAnswer(claims: claims, notFound: false), scripts: scripts).claims
        var out = [VerifiedCitation?](repeating: nil, count: citations.count)
        for claim in kept { if let i = Int(claim.text), i < out.count { out[i] = claim.citations.first } }
        return out
    }

    /// Runs the extraction. `progress(i, n)` is called before chunk i of n. Throws on a failed or cancelled request: nothing
    /// is returned then (a cancelled run leaves nothing behind).
    public static func run(
        _ input: CanonExtractionInput, completer: any AiCompleter, makeID: @escaping @Sendable () -> String = { "prop-" + UUID().uuidString.lowercased() },
        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }, onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> CanonExtractionResult {
        let chunks = chunks(of: input.scripts)
        var seen = Set(input.rejected)
        for fact in input.accepted { if let key = CanonKey.key(of: fact, in: input.bible) { seen.insert(key) } }
        let acceptedIDs = Set(input.accepted.map(\.id))
        var result = CanonExtractionResult(proposals: [], droppedQuotes: 0, ignored: 0, duplicates: 0, chunks: chunks.count)
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            progress(index + 1, chunks.count)
            let prompt = buildCanonPrompt(
                scriptPath: chunk.scriptPath, headings: chunk.headings, text: chunk.text,
                accepted: acceptedFacts(namedIn: chunk.text, bible: input.bible, accepted: input.accepted))
            let answer = try await AssistantTasks.canonFacts(prompt: prompt, projectContext: input.projectContext, completer: completer, onEvent: onEvent)
            result.ignored += answer.ignored
            let scripts = input.scripts.filter { $0.path == chunk.scriptPath }
            let found = resolve(
                answer.facts.map { UniverseCitation(script: chunk.scriptPath, scene: $0.scene, quote: $0.quote) }, in: scripts)
            for (fact, citation) in zip(answer.facts, found) {
                guard let citation else { result.droppedQuotes += 1; continue }
                let candidate = CanonProposal(
                    id: makeID(), sheetName: fact.sheet, field: fact.field, text: jsLimited(fact.statement),
                    sources: [SourceRef(script: citation.scriptPath, scene: jsLimited(citation.heading, 300), quote: jsLimited(citation.quote, 500))],
                    conflictsWith: fact.conflictsWith.flatMap { acceptedIDs.contains($0) ? $0 : nil })
                if candidate.sheetName.isEmpty || candidate.text.isEmpty { result.ignored += 1; continue }
                let key = CanonKey.key(of: candidate, in: input.bible)
                if seen.contains(key) { result.duplicates += 1; continue }
                seen.insert(key)
                if result.proposals.count < 500 { result.proposals.append(candidate) }
            }
        }
        return result
    }

    private static func jsLimited(_ text: String, _ limit: Int = 4_000) -> String {
        text.utf16.count <= limit ? text : String(decoding: Array(text.utf16.prefix(limit)), as: UTF16.self)
    }
}
