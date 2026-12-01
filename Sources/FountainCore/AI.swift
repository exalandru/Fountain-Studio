import Foundation

// Prompt builders and response parsers of the assistant: the pure part of
// src/shared/ai/index.ts and src/shared/ai/rewrite-contract.ts. No provider, no network
// (FountainAI, Step 9). The prompt texts are byte-identical to the TypeScript ones; the golden
// parity tests (`ai` module) compare them.

/// The reader's language: report prompts name it, prompts whose output goes back into the
/// screenplay never do.
public enum PromptLocale: String, Sendable, CaseIterable { case en, fr }

private func languageName(_ locale: PromptLocale) -> String { locale == .en ? "English" : "French" }

private func reportLanguage(_ locale: PromptLocale) -> String {
    "Write every description and suggestion in \(languageName(locale)). Quote the screenplay verbatim, in its own language, never translated."
}

private let excerptLanguage = "Answer in the language of the excerpt, never in another."

public enum AiChatMode: String, Sendable { case factual, creative }

/// `modeTemperature`.
public func modeTemperature(_ mode: AiChatMode) -> Double { mode == .factual ? 0.2 : 0.7 }

/// `approximateTokens`: a conservative provider-neutral estimate (3.5 code points per token).
public func approximateTokens(_ text: String) -> Int {
    if text.isEmpty { return 0 }
    return max(1, Int((Double(text.unicodeScalars.count) / 3.5).rounded(.up)))
}

/// Longest context handed to a model for one sheet, and for each list-shaped part of the project context
/// (`ProjectContextBuilder`): about four thousand tokens.
public let maxBibleContextCharacters = 12_000

// MARK: Rewrite

public let rewriteSystemPrompt = """
    You rewrite an exact selected excerpt of a Fountain screenplay.
    You produce exactly three genuinely different variants of that selected text only. \(excerptLanguage)
    You keep the meaning and the character's voice.
    You must not expand the screenplay scope beyond the selection:
    - do not invent scene headings (INT./EXT./EST./I/E.)
    - do not invent character cues, dialogue blocks, parentheticals, or transitions
    - do not invent shot headings or camera directions (CAMERA, TRAVELLING, GROS PLAN, CLOSE-UP, and similar)
    - do not continue the scene or add neighbouring narrative
    - do not add Markdown or Fountain emphasis markers that the selection does not already use
    - do not explain your choices or quote the original
    A more visual or cinematic style means more evocative prose about what can be seen — not coverage, camera moves, or screenplay structure.
    Answer with nothing but a valid JSON object of the form {"variants":["...", "...", "..."]}, no Markdown fences and no commentary.
    """

public struct RewritePromptInput: Sendable {
    public var selection: String
    public var elementKind: String
    public var speaker: String?
    public var tone: RewriteTone
    public var customStyle: String

    public init(selection: String, elementKind: String, speaker: String?, tone: RewriteTone, customStyle: String) {
        self.selection = selection
        self.elementKind = elementKind
        self.speaker = speaker
        self.tone = tone
        self.customStyle = customStyle
    }
}

private func toneInstruction(_ tone: RewriteTone) -> String {
    switch tone {
    case .neutral: return "Neutral, natural, faithful to the text."
    case .concise: return "Tighter, without losing anything essential."
    case .cinematic:
        return "More visual and cinematic prose: favour imagery of what can be seen and felt, without camera directions or screenplay structure."
    case .dramatic: return "More dramatic, with more tension and more at stake."
    case .comic: return "Lighter or funnier, without breaking the scene apart."
    case .formal: return "In a formal register."
    case .colloquial: return "In a colloquial, spoken register."
    case .custom: return ""
    }
}

public func buildRewritePrompt(_ input: RewritePromptInput) -> String {
    let style: String
    if input.tone == .custom {
        let custom = decode(jsTrim(units(input.customStyle)))
        style = custom.isEmpty ? toneInstruction(.neutral) : custom
    } else {
        style = toneInstruction(input.tone)
    }
    let hasSpeaker = !(input.speaker ?? "").isEmpty
    let speakerLine =
        hasSpeaker || exactlyEqual(input.elementKind, "dialogue") || exactlyEqual(input.elementKind, "parenthetical")
        ? "Speaking character: \(input.speaker ?? "none")\n" : ""
    return """
        Rewrite the selected passage as three variants.

        Fountain kind of the selection: \(input.elementKind)
        \(speakerLine)Requested style: \(style)

        Rewrite ONLY the text inside <selection>. Output three rewrites of that text alone — never the surrounding scene.

        <selection>
        \(input.selection)
        </selection>
        """
}

// MARK: Synonyms and names

public let synonymSystemPrompt = """
    You suggest synonyms that suit a screenplay.
    You respect the register and the precise sense the word carries in its context. \(excerptLanguage)
    Answer with nothing but a valid JSON object of the form {"suggestions":["..."]}, no Markdown fences and no commentary.
    Offer at most ten words or short phrases, with no explanation.
    """

public func buildSynonymPrompt(word: String, sceneContext: String) -> String {
    """
    Suggest up to ten synonyms for the selected word, fitting the exact use it has in the scene.

    <scene>
    \(sceneContext)
    </scene>

    <word>
    \(word)
    </word>
    """
}

public let characterNamesSystemPrompt = """
    You suggest character names for a narrative work.
    You respect the period, place, genre and tone the context lets you infer, and the language the
    screenplay is written in — a name is read aloud by the people in it.
    Answer with nothing but a valid JSON object of the form {"suggestions":["..."]}, no Markdown fences and no commentary.
    Offer at most ten distinct full names, with no explanation, and no surrounding commentary.
    """

public enum CharacterNameStyle: String, Sendable, CaseIterable { case common, rare, creative }

public func buildCharacterNamesPrompt(
    currentName: String, existingNames: [String], sceneContext: String, style: CharacterNameStyle = .common
) -> String {
    let instruction: String
    switch style {
    case .common:
        instruction = "Offer ordinary, natural names, the kind used every day in the language and culture the text implies."
    case .rare:
        instruction = "Offer real, credible names, but markedly less common ones — without drifting into invented names."
    case .creative:
        instruction = "Offer fictional, invented or strongly imaginative names, suited to the genre and world of the work."
    }
    let used = existingNames.joined(separator: ", ")
    return """
        Suggest up to ten alternative names for the character "\(currentName)".
        Requested style: \(instruction)
        Avoid names already in use: \(used.isEmpty ? "none" : used).

        <scene>
        \(sceneContext)
        </scene>
        """
}

// MARK: Reports

public func inconsistencySystemPrompt(_ locale: PromptLocale) -> String {
    """
    You analyse a screenplay's consistency.
    You report only precise contradictions or risks, each backed by the passages you were given.
    You tell apart physical continuity, chronology, characterisation, geography, plot logic and contradictory dialogue.
    \(reportLanguage(locale))
    Answer with nothing but valid JSON, no Markdown and no commentary.
    """
}

private let findingShape =
    #"{"items":[{"type":"continuity|chronology|character|location|plot|dialogue","severity":"info|minor|major","description":"...","references":[{"sceneNumber":"...","heading":"...","quote":"..."}],"suggestion":"..."}]}"#

public func buildInconsistencyPrompt(screenplay: String) -> String {
    """
    Analyse the whole screenplay for inconsistencies.
    Return \(findingShape).
    Every reference must carry the scene number AND its heading, plus a short quotation.

    <screenplay>
    \(screenplay)
    </screenplay>
    """
}

public func buildFactExtractionPrompt(screenplayChunk: String) -> String {
    """
    Extract one factual record per scene: number, heading, characters present, location, time, objects, injuries or states, events, and what the characters know.
    Return {"facts":[{"sceneNumber":"...","heading":"...","characters":[],"location":"...","time":"...","objects":[],"states":[],"events":[],"knowledge":[]}]}.

    <screenplay>
    \(screenplayChunk)
    </screenplay>
    """
}

public func buildFactCrossCheckPrompt(facts: String) -> String {
    """
    Check the factual records against one another and find the inconsistencies across the whole screenplay.
    Return \(findingShape).

    <facts>
    \(facts)
    </facts>
    """
}

public func voiceConsistencySystemPrompt(_ locale: PromptLocale) -> String {
    """
    You analyse how consistent one character's voice is across a screenplay.
    A voice is made of register, verbal tics and habits, sentence length and rhythm, the vocabulary that belongs to this character, and the way they go at a subject or dodge it.
    A voice is not a straitjacket: a character legitimately shifts register depending on who they are speaking to, under emotion, when they lie, or when they are playing a part. You report only breaks that no situation would justify.
    You are given their lines alone, without the action around them: where a break could be explained by dramatic context you cannot see, you stay quiet rather than speculate.
    \(reportLanguage(locale))
    Answer with nothing but valid JSON, no Markdown and no commentary.
    """
}

public func buildVoiceConsistencyPrompt(characterName: String, context: String) -> String {
    """
    Analyse how consistent \(characterName)'s voice is.
    Establish their dominant voice across all their lines first, then keep only the lines that depart from it without reason.
    Return {"items":[{"type":"voice","severity":"info|minor|major","description":"...","references":[{"sceneNumber":"...","heading":"...","quote":"..."}],"suggestion":"..."}]}.
    Every reference carries the scene number AND heading exactly as given in brackets, and quotes the offending line word for word.
    A consistent voice is answered with {"items":[]}: that is a valid result, not a failure.

    <lines>
    \(context)
    </lines>
    """
}

public func structuralRepetitionSystemPrompt(_ locale: PromptLocale) -> String {
    """
    You look for structural repetition in a screenplay: two scenes doing the same job, the same beat played twice, information revealed again as though it were new, the same dramatic move run a second time unchanged.
    Repeated words and turns of phrase are not your concern: those are found elsewhere, by other means.
    A deliberate return is not a repetition: a motif that comes back changed, an answer to an earlier scene, a ritual that decays — these are craft. You report only what is treading water.
    You have a one-line summary per scene and nothing more: where you cannot decide without the text, you abstain.
    \(reportLanguage(locale))
    Answer with nothing but valid JSON, no Markdown and no commentary.
    """
}

public func buildStructuralRepetitionPrompt(digest: String) -> String {
    """
    Find the structural repetitions in this screenplay.
    Return {"items":[{"type":"repetition","severity":"info|minor|major","description":"...","references":[{"sceneNumber":"...","heading":"...","quote":"..."}],"suggestion":"..."}]}.
    Every finding cites at least TWO scenes — the ones that repeat — with the number and heading exactly as given. The quote field carries the scene's summary.
    The suggestion says what the second scene could do instead, or which of the two should go.
    A screenplay that never treads water is answered with {"items":[]}: that is a valid result, not a failure.

    <scenes>
    \(digest)
    </scenes>
    """
}

/// Every speech by one character, each tagged `[number · heading]`; parentheticals are kept.
public func buildCharacterVoiceContext(scenes: [SceneView], characterName: String) -> String {
    var chunks: [String] = []
    for scene in scenes {
        let tag = "[\(scene.number) · \(scene.heading)]"
        for element in scene.elements {
            guard let speaker = element.speaker, exactlyEqual(speaker, characterName) else { continue }
            if element.kind == .dialogue {
                chunks.append("\(tag)\n\(characterName): \(element.text)")
            } else if element.kind == .parenthetical {
                chunks.append("\(tag)\n\(characterName) \(element.text)")
            }
        }
    }
    return chunks.joined(separator: "\n\n")
}

// MARK: Bible

public let bibleSystemPrompt = """
    You draft one sheet of a screenplay's bible, from the screenplay itself.
    You write only what the text establishes or clearly implies. You invent no past, no motivation and no physical detail the screenplay does not carry: a bible is used as a reference, so anything invented in it becomes a false fact.
    Where the screenplay says nothing about a field, you return an empty string for that field. An empty field is a correct answer, not a failure — and it shows the author where their screenplay is silent.
    You write in the present tense, in short sentences, with no remarks about your own work.
    You write in the language of the screenplay, since the author reads this sheet beside it.
    Answer with nothing but valid JSON, no Markdown and no commentary.
    """

public func buildBibleDraftPrompt(kind: String, name: String, fields: [String], context: String) -> String {
    let shape = fields.map { "\"\($0)\":\"...\"" }.joined(separator: ",")
    return """
        Draft the bible sheet for \(kind) "\(name)".
        Return {"fields":{\(shape)}}.
        Add no other key. Leave an empty string in any field the screenplay does not establish.

        <screenplay>
        \(context)
        </screenplay>
        """
}

// MARK: Chunking

/// Groups complete scenes without cutting one in the middle.
public func chunkScenes(_ scenes: [String], maximumTokens: Int = 20_000) -> [String] {
    var chunks: [String] = []
    var current = ""
    for scene in scenes {
        let candidate = current.isEmpty ? scene : "\(current)\n\n\(scene)"
        if !current.isEmpty && approximateTokens(candidate) > maximumTokens {
            chunks.append(current)
            current = scene
        } else {
            current = candidate
        }
    }
    if !current.isEmpty { chunks.append(current) }
    return chunks
}

// MARK: Parsers

/// `raw.trim().replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '')`.
func stripJSONFence(_ raw: String) -> String {
    var u = jsTrim(units(raw))
    let fence = units("```")
    if startsWith(u, fence) {
        var k = 3
        if ciMatches(u, at: k, "JSON") { k += 4 }
        while k < u.count, isJSSpace(u[k]) { k += 1 }
        u = Array(u[k...])
    }
    if u.count >= 3, Array(u.suffix(3)) == fence {
        var end = u.count - 3
        while end > 0, isJSSpace(u[end - 1]) { end -= 1 }
        u = Array(u[..<end])
    }
    return decode(u)
}

private func parseFenced(_ raw: String) -> JSONValue? { try? JSONValue.parse(stripJSONFence(raw)) }

/// Strict rewrite payload: exactly three distinct non-empty strings. Extras are not truncated,
/// a short list is not padded, commentary around the JSON is rejected.
public func parseRewriteVariants(_ raw: String) -> [String] {
    guard let parsed = parseFenced(raw), isObjectLike(parsed) else { return [] }
    guard let variants = Rec(parsed)["variants"]?.arrayValue, variants.count == 3 else { return [] }
    var normalized: [String] = []
    for value in variants {
        guard let text = value.stringValue else { return [] }
        normalized.append(decode(jsTrim(units(text))))
    }
    if normalized.contains(where: { $0.isEmpty }) { return [] }
    if Set(normalized.map { ExactString(value: $0) }).count != 3 { return [] }
    return normalized
}

/// Why a rewrite payload was refused.
public enum RewriteContractFailure: String, Sendable { case shape, scope, formatting, camera }

public enum RewriteContractResult: Equatable, Sendable {
    case accepted([String])
    case rejected(RewriteContractFailure)
}

/// Parse, then enforce the selection-scope contract.
public func acceptRewriteVariants(_ raw: String, selection: String) -> RewriteContractResult {
    enforceRewriteContract(selection: selection, variants: parseRewriteVariants(raw))
}

/// `parseShortSuggestions`: a JSON object with a `suggestions` array; strings only, trimmed,
/// distinct, at most `maximum`.
public func parseShortSuggestions(_ raw: String, maximum: Int = 10) -> [String] {
    guard let parsed = parseFenced(raw), isObjectLike(parsed),
        let list = Rec(parsed)["suggestions"]?.arrayValue
    else { return [] }
    var seen = Set<ExactString>()
    var out: [String] = []
    for value in list {
        guard let text = value.stringValue else { continue }
        let trimmed = decode(jsTrim(units(text)))
        if trimmed.isEmpty { continue }
        if seen.insert(ExactString(value: trimmed)).inserted { out.append(trimmed) }
    }
    return Array(out.prefix(maximum))
}

/// Character-name suggestions that can be inserted as cue text.
public func parseCharacterNameSuggestions(_ raw: String, maximum: Int = 10) -> [String] {
    parseShortSuggestions(raw, maximum: maximum).filter(isPlausibleCharacterName)
}

public func isPlausibleCharacterName(_ name: String) -> Bool {
    let t = jsTrim(units(name))
    if t.isEmpty || t.count > 80 { return false }
    if t.contains(0x0A) || t.contains(0x0D) { return false }
    if t.contains(where: { $0 == 0x21 || $0 == 0x3F || $0 == 0x3B || $0 == 0x3A }) { return false }
    // Commentary or instruction the model sometimes adds: /^(je\b|i\b|here'?s\b|voici\b|suggest|try|consider|maybe)\b/i
    func boundary(_ k: Int) -> Bool { isWordBoundary(t, k) }
    var matched = false
    if ciMatches(t, at: 0, "JE"), boundary(2) { matched = true }
    if !matched, ciMatches(t, at: 0, "I"), boundary(1) { matched = true }
    if !matched, ciMatches(t, at: 0, "HERE") {
        if ciMatches(t, at: 4, "'S"), boundary(6) { matched = true }
        if !matched, ciMatches(t, at: 4, "S"), boundary(5) { matched = true }
    }
    if !matched, ciMatches(t, at: 0, "VOICI"), boundary(5) { matched = true }
    for word in ["SUGGEST", "TRY", "CONSIDER", "MAYBE"] where !matched {
        if ciMatches(t, at: 0, word), boundary(word.utf8.count) { matched = true }
    }
    if matched { return false }
    // A full sentence is not a character cue: more than five whitespace-separated words.
    var words = 0
    var inWord = false
    for unit in t {
        if isJSSpace(unit) { inWord = false } else if !inWord { inWord = true; words += 1 }
    }
    return words <= 5
}

/// `parseInconsistencies`. `now` stands for `Date.now()` in the ids (`inconsistency-<now>-<index>`).
public func parseInconsistencies(_ raw: String, now: Int) -> [Finding] {
    guard let parsed = parseFenced(raw), let list = Rec(parsed)["items"]?.arrayValue else { return [] }
    var out: [Finding] = []
    for (index, candidate) in list.prefix(500).enumerated() {
        guard isObjectLike(candidate) else { continue }
        let item = Rec(candidate)
        guard let type = item.string("type").flatMap(FindingType.init(rawValue:)),
            let severity = item.string("severity").flatMap(FindingSeverity.init(rawValue:)),
            let description = item.string("description")
        else { continue }
        var references: [FindingReference] = []
        if let values = item["references"]?.arrayValue {
            for value in values.prefix(20) {
                guard isObjectLike(value) else { continue }
                let reference = Rec(value)
                guard let number = reference.string("sceneNumber"), let heading = reference.string("heading"),
                    let quote = reference.string("quote")
                else { continue }
                references.append(
                    FindingReference(
                        sceneNumber: jsPrefix(number, 40), heading: jsPrefix(heading, 300), quote: jsPrefix(quote, 500)))
            }
        }
        out.append(
            Finding(
                id: "inconsistency-\(now)-\(index)", type: type, severity: severity,
                description: jsPrefix(description, 4_000), references: references,
                suggestion: item.string("suggestion").map { jsPrefix($0, 4_000) } ?? "", status: .open))
    }
    return out
}

/// `parseBibleDraft`: only the fields that were asked for, non-blank ones only.
public func parseBibleDraft(_ raw: String, allowed: [String]) -> OrderedMap<String> {
    var result = OrderedMap<String>()
    guard let parsed = parseFenced(raw), isObjectLike(parsed), let fields = Rec(parsed)["fields"],
        isObjectLike(fields)
    else { return result }
    let source = Rec(fields)
    for field in allowed {
        if let value = source.string(field), !jsTrim(units(value)).isEmpty {
            result[field] = jsPrefix(value, 4_000)
        }
    }
    return result
}

// MARK: Rewrite contract

private let structuralKinds: Set<ElementKind> = [
    .sceneHeading, .character, .dialogue, .parenthetical, .transition, .section, .synopsis, .centered,
    .pageBreak, .lyrics,
]

private let bareTransitions: [String] = [
    "FADE OUT.", "FADE OUT", "CUT TO BLACK.", "CUT TO BLACK", "FADE TO BLACK.", "FADE TO BLACK", "FIN",
    "THE END", "GÉNÉRIQUE FIN",
]

private func elementKinds(_ text: String) -> [ElementKind] { parseScreenplay(text).elements.map(\.kind) }

private func emphasis(_ text: String) -> (bold: Bool, italic: Bool, underline: Bool) {
    var out = (bold: false, italic: false, underline: false)
    for span in parseInline(text) {
        out.bold = out.bold || span.bold
        out.italic = out.italic || span.italic
        out.underline = out.underline || span.underline
    }
    return out
}

/// `text.split(/\r?\n/)`, each line trimmed, empty ones skipped.
private func trimmedLines(_ text: String) -> [Units] {
    var lines: [Units] = []
    var current = Units()
    for unit in text.utf16 {
        if unit == 0x0A {
            if current.last == 0x0D { current.removeLast() }
            lines.append(current)
            current = []
        } else {
            current.append(unit)
        }
    }
    lines.append(current)
    return lines.map(jsTrim).filter { !$0.isEmpty }
}

private func lineLooksLikeTransition(_ trimmed: Units) -> Bool {
    if trimmed.first == 0x3E {
        // /^>\s*\S/
        var k = 1
        while k < trimmed.count, isJSSpace(trimmed[k]) { k += 1 }
        if k < trimmed.count { return true }
    }
    let text = decode(trimmed)
    if !isUpperCase(text) { return false }
    // /\bTO:$/
    let to = units("TO:")
    if trimmed.count >= 3, Array(trimmed.suffix(3)) == to, isWordBoundary(trimmed, trimmed.count - 3) { return true }
    return bareTransitions.contains { exactlyEqual($0, text) }
}

private func hasTransitionLines(_ text: String) -> Bool { trimmedLines(text).contains(where: lineLooksLikeTransition) }

/// One alternative of the camera-line pattern.
private enum CameraToken {
    case word(String)
    case spaces
    case optionalHyphenOrSpace
    case accentedE
}

private let cameraAlternatives: [[CameraToken]] = [
    [.word("CAM"), .accentedE, .word("RA")], [.word("CAMERA")], [.word("TRAVELLING")], [.word("TRAVELING")],
    [.word("GROS"), .spaces, .word("PLAN")],
    [.word("PLAN"), .spaces, .word("RAPPROCH"), .accentedE],
    [.word("PLAN"), .spaces, .word("SUR")],
    [.word("CLOSE"), .optionalHyphenOrSpace, .word("UP")],
    [.word("CLOSE"), .spaces, .word("ON")],
    [.word("WIDE"), .spaces, .word("SHOT")], [.word("INSERT")], [.word("POV")], [.word("TILT")],
    [.word("PAN")], [.word("ZOOM")], [.word("DOLLY")], [.word("TRACKING"), .spaces, .word("SHOT")],
]

/// `/^(?:...)\b/i` on a trimmed line.
private func cameraLineMatches(_ line: Units) -> Bool {
    func match(_ tokens: ArraySlice<CameraToken>, _ at: Int) -> Bool {
        guard let token = tokens.first else { return isWordBoundary(line, at) }
        let rest = tokens.dropFirst()
        switch token {
        case .word(let word):
            guard ciMatches(line, at: at, word) else { return false }
            return match(rest, at + word.utf8.count)
        case .spaces:
            var k = at
            while k < line.count, isJSSpace(line[k]) { k += 1 }
            return k > at && match(rest, k)
        case .optionalHyphenOrSpace:
            if at < line.count, line[at] == 0x2D || line[at] == 0x20, match(rest, at + 1) { return true }
            return match(rest, at)
        case .accentedE:
            guard at < line.count, [0x45, 0x65, 0xC9, 0xE9].contains(line[at]) else { return false }
            return match(rest, at + 1)
        }
    }
    return cameraAlternatives.contains { match($0[...], 0) }
}

private func hasCameraStructure(_ text: String) -> Bool { trimmedLines(text).contains(where: cameraLineMatches) }

/// True when `variant` invents Fountain structure absent from `selection`.
public func introducesStructuralEscape(selection: String, variant: String) -> Bool {
    let allowed = Set(elementKinds(selection))
    for kind in elementKinds(variant) where structuralKinds.contains(kind) && !allowed.contains(kind) {
        return true
    }
    return !hasTransitionLines(selection) && hasTransitionLines(variant)
}

/// True when `variant` introduces emphasis the selection did not use.
public func introducesEmphasisDrift(selection: String, variant: String) -> Bool {
    let source = emphasis(selection)
    let next = emphasis(variant)
    return (next.bold && !source.bold) || (next.italic && !source.italic) || (next.underline && !source.underline)
}

/// True when `variant` adds camera or shot instruction lines absent from `selection`.
public func introducesCameraStructure(selection: String, variant: String) -> Bool {
    if hasCameraStructure(selection) { return false }
    return hasCameraStructure(variant)
}

/// Accepts a parsed rewrite payload only when every variant respects the selection's scope.
public func enforceRewriteContract(selection: String, variants: [String]) -> RewriteContractResult {
    if variants.count != 3 { return .rejected(.shape) }
    for variant in variants {
        if jsTrim(units(variant)).isEmpty { return .rejected(.shape) }
        if introducesStructuralEscape(selection: selection, variant: variant) { return .rejected(.scope) }
        if introducesEmphasisDrift(selection: selection, variant: variant) { return .rejected(.formatting) }
        if introducesCameraStructure(selection: selection, variant: variant) { return .rejected(.camera) }
    }
    return .accepted(variants)
}
