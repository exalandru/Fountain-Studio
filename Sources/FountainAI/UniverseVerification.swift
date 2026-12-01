import FountainCore
import Foundation

// Ask the universe, the verification (plan step 7, I-P7, D-F). Every citation of an answer is resolved against the CURRENT
// text of the cited script with the quote locator of the findings (`locate`, FindingLocator.swift: exact, then without case,
// accents, curly quotes and spacing, then the leading words of a shortened quote). No second locator exists.

/// A citation that was found in the text: what the card shows and where a click goes.
public struct VerifiedCitation: Equatable, Sendable {
    /// The script, as the project knows it (path below the root).
    public var scriptPath: String
    public var scriptName: String
    public var sceneNumber: String
    public var heading: String
    /// UTF-16 offset of the scene's heading in the script's text now.
    public var sceneOffset: Int
    /// UTF-16 offset of the quoted passage in the script's text now (a click goes there).
    public var quoteOffset: Int
    /// The text the locator found in the script, white space collapsed. When the model quoted a passage only by its
    /// leading words, this is what the script says there, never the model's tail.
    public var quote: String
}

public struct VerifiedClaim: Equatable, Sendable {
    public var text: String
    public var citations: [VerifiedCitation]
}

/// What the card shows.
public struct VerifiedAnswer: Equatable, Sendable {
    /// Claims with at least one citation found in the text.
    public var claims: [VerifiedClaim]
    /// Claims left out: no citation at all, or none that the scripts back.
    public var dropped: Int
    /// The model said so, or no claim survived: the card says "not found in the canon".
    public var notFound: Bool

    public init(claims: [VerifiedClaim] = [], dropped: Int = 0, notFound: Bool = true) {
        self.claims = claims
        self.dropped = dropped
        self.notFound = notFound
    }
}

public enum UniverseVerification {
    /// Drops every citation the scripts do not back, then every claim left without one (counted).
    public static func verify(_ answer: UniverseAnswer, scripts: [UniverseScriptText]) -> VerifiedAnswer {
        var spans: [String: [SceneSpan]] = [:]
        func scenes(of script: UniverseScriptText) -> [SceneSpan] {
            if let hit = spans[script.path] { return hit }
            let made = sceneSpans(of: script.text)
            spans[script.path] = made
            return made
        }
        var kept: [VerifiedClaim] = []
        var dropped = 0
        for claim in answer.claims {
            var found: [VerifiedCitation] = []
            for citation in claim.citations {
                guard let script = resolveScript(citation.script, in: scripts),
                    let hit = resolve(citation, in: script, scenes: scenes(of: script))
                else { continue }
                if !found.contains(hit) { found.append(hit) }
            }
            if found.isEmpty { dropped += 1 } else { kept.append(VerifiedClaim(text: claim.text, citations: found)) }
        }
        return VerifiedAnswer(claims: kept, dropped: dropped, notFound: answer.notFound || kept.isEmpty)
    }

    /// The scene spans of a text, as the analysis cuts them: from a heading to the next heading (or the end).
    public static func sceneSpans(of text: String) -> [SceneSpan] {
        let scenes = parseScreenplay(text).scenes
        return scenes.enumerated().map { i, scene in
            let end = i + 1 < scenes.count ? scenes[i + 1].range.from : scene.range.to
            return SceneSpan(number: scene.number, heading: scene.heading, range: NSRange(location: scene.range.from, length: max(0, end - scene.range.from)))
        }
    }

    /// D-F: the cited path when it is a member's; else the member with that file name, ONE candidate only (a script moved to
    /// another folder is found again; two scripts with that name make the citation unresolvable). The file name is compared
    /// without its `.fountain` extension, so a model that names the script rather than its path is understood too.
    public static func resolveScript(_ cited: String, in scripts: [UniverseScriptText]) -> UniverseScriptText? {
        let trimmed = cited.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = scripts.first(where: { $0.path == trimmed }) { return exact }
        let wanted = bareName(trimmed)
        guard !wanted.isEmpty else { return nil }
        let candidates = scripts.filter { bareName($0.path) == wanted }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func bareName(_ path: String) -> String {
        let file = path.split(separator: "/").last.map(String.init) ?? path
        return file.hasSuffix(".fountain") ? String(file.dropLast(".fountain".count)) : file
    }

    /// The scene(s) of that heading (case and accents folded) are tried in order: a heading can head several scenes, and the
    /// quote must be in one of them, not in another scene.
    private static func resolve(_ citation: UniverseCitation, in script: UniverseScriptText, scenes: [SceneSpan]) -> VerifiedCitation? {
        let quote = citation.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return nil }
        let text = script.text as NSString
        for scene in scenes where foldedEquals(scene.heading, citation.scene.trimmingCharacters(in: .whitespacesAndNewlines)) {
            let reference = FindingReference(sceneNumber: scene.number, heading: scene.heading, quote: quote)
            guard let located = locate(reference: reference, scenes: [scene], text: text), located.quoteFound,
                NSMaxRange(located.range) <= text.length
            else { continue }
            let found = text.substring(with: located.range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !found.isEmpty else { continue }
            return VerifiedCitation(
                scriptPath: script.path, scriptName: script.name, sceneNumber: scene.number, heading: scene.heading,
                sceneOffset: scene.range.location, quoteOffset: located.range.location, quote: found)
        }
        return nil
    }
}
