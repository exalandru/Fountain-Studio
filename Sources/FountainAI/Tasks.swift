import FountainCore
import Foundation

// The assistant's commands (src/renderer/ai/*Panel.tsx, RewriteDialog.tsx, CharacterNameDialog.tsx,
// bible/BiblePanel.tsx): each builds its prompt with the Core builders, asks the model through an `AiCompleter`,
// parses the answer with the Core parsers and, where the TypeScript did, repairs a malformed answer ONCE.
// Nothing here starts on its own: the caller is an explicit author action (I7).

public protocol AiCompleter: Sendable {
    /// Streams a chat and returns its whole text. `command` names the author action.
    func complete(_ request: ChatRequest, command: String, onEvent: @escaping @Sendable (AiEvent) -> Void) async throws -> String
}

/// The active profile and its key, resolved at each request, through the client. For OpenAI it is either the API
/// key or the ChatGPT plan, as the author chose: the app never moves from one to the other by itself.
public final class AiService: AiCompleter, @unchecked Sendable {
    public let client: AiClient
    public let profiles: AiProfileStore
    public let keys: AiKeys
    public let chatGPT: ChatGPTSession?
    /// The session, the plan's limit state or the model list changed (the interface re-reads).
    public var planChanged: @Sendable () -> Void = {}
    private let lock = NSLock()
    private var limited = false

    public init(client: AiClient, profiles: AiProfileStore, keys: AiKeys, chatGPT: ChatGPTSession? = nil) {
        self.client = client
        self.profiles = profiles
        self.keys = keys
        self.chatGPT = chatGPT
        profiles.migrate(keys: keys)
    }

    /// How OpenAI is paid. Nothing chosen: the key when one is stored, as before.
    public var openAIAccess: OpenAIAccess {
        profiles.openAIAccess ?? (keys.hasKey(for: ProviderKind.openai.rawValue) ? .key : .none)
    }

    private func onPlan(_ profile: ConnectionProfile) -> Bool {
        chatGPT != nil && profile.provider == .openai && openAIAccess == .plan
    }

    /// The helpers are OpenAI on the ChatGPT plan.
    public var usesChatGPTPlan: Bool { onPlan(profiles.load().active) }

    /// The plan's model: the chosen one while the account lists it, else the first listed.
    public var planModel: ChatGPTModel? {
        let models = profiles.planModels
        return models.first { $0.slug == profiles.planModel } ?? models.first
    }

    /// The profile commands run with; on the plan, its model is one of the account's.
    public var activeProfile: ConnectionProfile {
        var profile = profiles.load().active
        if onPlan(profile) { profile.model = planModel?.slug ?? "" }
        return profile
    }

    /// A command can be sent. Reads the Keychain, sends nothing.
    public var isReady: Bool {
        let profile = activeProfile
        if onPlan(profile) { return chatGPT?.status.planEnabled == true }
        if profile.provider == .openai && openAIAccess != .key { return false }
        return !ProviderPresets.preset(profile.provider).apiKeyRequired || keys.hasKey(for: profile.id, at: profile.baseUrl)
    }

    /// The plan refused the last request for its usage limit.
    public var planLimitReached: Bool { lock.lock(); defer { lock.unlock() }; return limited }

    public func setPlanLimitReached(_ value: Bool) {
        lock.lock(); let changed = limited != value; limited = value; lock.unlock()
        if changed { planChanged() }
    }

    public func complete(_ request: ChatRequest, command: String, onEvent: @escaping @Sendable (AiEvent) -> Void) async throws -> String {
        let profile = activeProfile
        if onPlan(profile), let chatGPT {
            return try await planComplete(chatGPT, profile, request, command: command, onEvent: onEvent)
        }
        // A stored key the author has not chosen (signed out of the plan) is not used.
        if profile.provider == .openai && openAIAccess != .key && keys.hasKey(for: profile.id, at: profile.baseUrl) { throw AiError(.openAINotSetUp) }
        if profile.provider == .openai && openAIAccess == .plan { throw AiError(.planSignIn) }
        let key = keys.key(for: profile.id, at: profile.baseUrl) ?? ""
        if key.isEmpty && ProviderPresets.preset(profile.provider).apiKeyRequired { throw AiError(.unauthorized, "No API key is stored for this profile.") }
        return try await client.chat(profile: profile, apiKey: key, request: request, command: command, onEvent: onEvent).text
    }

    /// One request on the plan. A refused token is renewed once; a temporary unavailability is retried twice.
    private func planComplete(
        _ session: ChatGPTSession, _ profile: ConnectionProfile, _ request: ChatRequest, command: String,
        onEvent: @escaping @Sendable (AiEvent) -> Void
    ) async throws -> String {
        setPlanLimitReached(false)
        do {
            if profile.model.isEmpty { try await refreshPlanModels() }
            var profile = profile
            profile.model = activeProfile.model
            let client = self.client
            let prepared = profile
            let work = Task { () -> String in
                var token = try await session.accessToken()
                var renewed = false
                var retries = 0
                while true {
                    try Task.checkCancellation()
                    do {
                        return try await client.planChat(
                            profile: prepared, accessToken: token, request: request, command: command, onEvent: onEvent
                        ).text
                    } catch is PlanTokenRefused where !renewed {
                        renewed = true
                        token = try await session.accessToken(stale: token)
                    } catch let error as AiError where error.code == .planUnavailable && error.detail.hasPrefix("HTTP") && retries < 2 {
                        // Refused before any answer: safe to ask again.
                        retries += 1
                        try await Task.sleep(for: self.planRetryDelay * retries)
                    }
                }
            }
            let id = try await session.track { work.cancel() }
            do {
                let text = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                await session.untrack(id)
                return text
            } catch {
                await session.untrack(id)
                throw error
            }
        } catch {
            let failure = AiClient.classify(error)
            if failure.code == .usageLimit { setPlanLimitReached(true) }
            if failure.code == .planSignIn { planChanged() }
            throw failure
        }
    }

    var planRetryDelay: Duration = .seconds(1)

    /// Asks the account for its models and keeps the list, so that opening the settings asks nothing.
    public func refreshPlanModels() async throws {
        guard let chatGPT else { return }
        let models = try await chatGPT.models()
        profiles.setPlanModels(models)
        planChanged()
    }

    /// « Test connection » on the plan: one minimal request.
    public func testPlan() async throws -> ConnectionTestResult {
        var profile = activeProfile
        profile.reasoningEnabled = false
        let started = ContinuousClock.now
        _ = try await complete(
            ChatRequest(mode: .factual, systemPrompt: "", messages: [ChatMessage(.user, "Reply only: OK")]),
            command: "ai.testConnection", onEvent: { _ in })
        let elapsed = ContinuousClock.now - started
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        return ConnectionTestResult(latencyMs: max(0, ms), model: planModel?.name ?? activeProfile.model)
    }
}

public enum AiCommand {
    public static let synonyms = "assistant.synonyms"
    public static let rewrite = "assistant.rewrite"
    public static let ask = "assistant.ask"
    public static let universe = "assistant.universe"
    public static let names = "assistant.names"
    public static let coherence = "assistant.coherence"
    public static let voice = "assistant.voice"
    public static let repetitions = "assistant.repetitions"
    public static let bible = "assistant.bible"
}

/// The author's words a failure in a task must show (the rewrite contract, an unusable answer).
public enum AssistantFailure: Error, Equatable, Sendable {
    case invalidResponse
    case tooLong
    case nothingToDraft
}

// MARK: Repair instructions (the TypeScript constants, byte for byte)

public let rewriteRepairInstruction = """
    Your previous reply was not valid for this task.
    Return only a JSON object {"variants":["...","...","..."]} with exactly three distinct rewrites of the selected text alone.
    Do not invent scene headings, character cues, dialogue blocks, transitions, camera directions, or Fountain/Markdown emphasis absent from the selection.
    No Markdown fences and no commentary.
    """

public let synonymRepairInstruction = """
    Your previous reply was not valid for this task.
    Return only a JSON object {"suggestions":["..."]} with at most ten synonym words or short phrases and no commentary.
    No Markdown fences.
    """

public let nameRepairInstruction = """
    Your previous reply was not valid for this task.
    Return only a JSON object {"suggestions":["..."]} with at most ten distinct character names and no commentary.
    No Markdown fences.
    """

/// One generation with at most one bounded repair: the first answer is asked again with the model's own reply
/// (cut to 4 000 characters) and the repair instruction.
func generateWithRepair<T: Sendable>(
    completer: any AiCompleter, command: String, system: String, userContent: String, repair: String, mode: AiChatMode,
    temperature: Double, onEvent: @escaping @Sendable (AiEvent) -> Void, accept: (String) -> T?
) async throws -> T {
    func run(_ messages: [ChatMessage]) async throws -> String {
        try await completer.complete(
            ChatRequest(mode: mode, systemPrompt: system, messages: messages, temperature: temperature, reasoning: .disabled),
            command: command, onEvent: onEvent)
    }
    var output = try await run([ChatMessage(.user, userContent)])
    if let value = accept(output) { return value }
    try Task.checkCancellation()
    onEvent(.restart)
    output = try await run([
        ChatMessage(.user, userContent), ChatMessage(.assistant, String(output.prefix(4_000))), ChatMessage(.user, repair),
    ])
    if let value = accept(output) { return value }
    throw AssistantFailure.invalidResponse
}

public enum AssistantTasks {
    /// Synonyms of a word or short phrase (at most ten).
    public static func synonyms(
        word: String, sceneContext: String, projectContext: String = "", completer: any AiCompleter,
        onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> [String] {
        try await generateWithRepair(
            completer: completer, command: AiCommand.synonyms, system: synonymSystemPrompt,
            userContent: ProjectContextBuilder.wrap(projectContext, around: buildSynonymPrompt(word: word, sceneContext: sceneContext)), repair: synonymRepairInstruction, mode: .creative,
            temperature: 0.7, onEvent: onEvent
        ) { let p = parseShortSuggestions($0); return p.isEmpty ? nil : p }
    }

    /// Three variants of a selection that passed the selection-scope contract.
    public static func rewrite(
        input: RewritePromptInput, projectContext: String = "", completer: any AiCompleter,
        onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> [String] {
        try await generateWithRepair(
            completer: completer, command: AiCommand.rewrite, system: rewriteSystemPrompt,
            userContent: ProjectContextBuilder.wrap(projectContext, around: buildRewritePrompt(input)),
            repair: rewriteRepairInstruction, mode: .creative, temperature: 0.8, onEvent: onEvent
        ) { raw -> [String]? in
            if case .accepted(let variants) = acceptRewriteVariants(raw, selection: input.selection) { return variants }
            return nil
        }
    }

    /// Character name ideas. The user prompt ends with a spread drawn at random (`spreadInitials`, three initials per
    /// request), and the answer loses the stock names of machine-written fiction and the names already in use
    /// (`dropStockAndUsedNames`); an answer with nothing left is repaired once, as an unusable one.
    public static func names(
        currentName: String, existingNames: [String], sceneContext: String, style: CharacterNameStyle, projectContext: String = "",
        spreadInitials: [Character] = drawNameSpreadInitials(),
        completer: any AiCompleter, onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> [String] {
        let prompt = buildCharacterNamesPrompt(currentName: currentName, existingNames: existingNames, sceneContext: sceneContext, style: style)
            + "\n\n" + buildNameSpreadInstruction(initials: spreadInitials)
        return try await generateWithRepair(
            completer: completer, command: AiCommand.names, system: characterNamesSystemPrompt,
            userContent: ProjectContextBuilder.wrap(projectContext, around: prompt),
            repair: nameRepairInstruction, mode: .creative, temperature: 0.9, onEvent: onEvent
        ) { raw -> [String]? in
            let p = dropStockAndUsedNames(parseCharacterNameSuggestions(raw), existingNames: existingNames, currentName: currentName)
            return p.isEmpty ? nil : p
        }
    }

    /// Free question about a selection (new in the native build: the Electron build had no Ask).
    public static func ask(
        question: String, selection: String, sceneContext: String, projectContext: String = "", completer: any AiCompleter,
        onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> String {
        let prompt = buildAskPrompt(question: question, selection: selection, sceneContext: sceneContext)
        let text = try await completer.complete(
            ChatRequest(
                mode: .creative, systemPrompt: askSystemPrompt, messages: [ChatMessage(.user, ProjectContextBuilder.wrap(projectContext, around: prompt))],
                temperature: 0.5),
            command: AiCommand.ask, onEvent: onEvent)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The question put to the model: the project context, then the retrieved passages (each block starts with its
    /// `[path · name · heading]` tag) and the question; one answer, at most one repair. A reply that is not the JSON shape
    /// after the repair throws `AssistantFailure.invalidResponse`: it is never shown as a cited answer.
    public static func universe(
        question: String, passages: [String], projectContext: String = "", completer: any AiCompleter,
        onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> UniverseAnswer {
        try await generateWithRepair(
            completer: completer, command: AiCommand.universe, system: universeSystemPrompt,
            userContent: ProjectContextBuilder.wrap(projectContext, around: buildUniversePrompt(question: question, passages: passages)),
            repair: universeRepairInstruction, mode: .factual, temperature: 0.2, onEvent: onEvent
        ) { parseUniverseAnswer($0) }
    }

    /// The facts one chunk of a script establishes (plan step 8): the project context, then the chunk's prompt (`buildCanonPrompt`);
    /// one answer, at most one repair. A reply that is not the JSON shape after the repair throws `AssistantFailure.invalidResponse`.
    /// The quotes are NOT checked here: `CanonExtractor` verifies them against the scripts (I-P7).
    static func canonFacts(
        prompt: String, projectContext: String, completer: any AiCompleter, onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> CanonRawAnswer {
        try await generateWithRepair(
            completer: completer, command: AiCommand.canon, system: canonSystemPrompt,
            userContent: ProjectContextBuilder.wrap(projectContext, around: prompt), repair: canonRepairInstruction,
            mode: .factual, temperature: 0.2, onEvent: onEvent
        ) { parseCanonFacts($0) }
    }

    /// One run of the sparring partner (plan step 9): the project context, then the card's prompt (`buildSparringPrompt`); one answer,
    /// at most one repair. A reply that is not the JSON shape after the repair throws `AssistantFailure.invalidResponse`: prose is never
    /// shown. The citations are NOT checked here: `Sparring.run` verifies them against the scripts (I-P7).
    static func sparring(
        kind: SparringKind, prompt: String, projectContext: String, completer: any AiCompleter,
        onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> SparringRawAnswer {
        try await generateWithRepair(
            completer: completer, command: AiCommand.sparring, system: sparringSystemPrompt(kind),
            userContent: ProjectContextBuilder.wrap(projectContext, around: prompt), repair: sparringRepairInstruction(kind),
            mode: kind == .contradictions ? .factual : .creative, temperature: kind == .contradictions ? 0.2 : 0.7, onEvent: onEvent
        ) { parseSparringItems($0) }
    }

    private static func report(
        command: String, system: String, prompt: String, projectContext: String, completer: any AiCompleter, now: Int,
        onPhase: @escaping @Sendable (AssistantPhase) -> Void
    ) async throws -> String {
        try await completer.complete(
            ChatRequest(
                mode: .factual, systemPrompt: system, messages: [ChatMessage(.user, ProjectContextBuilder.wrap(projectContext, around: prompt))],
                temperature: 0.2),
            command: command, onEvent: { if case .reasoning = $0 { onPhase(.reasoning) } else if case .chunk = $0 { onPhase(.answering) } })
    }

    /// Coherence of the whole script: one pass up to 50 000 tokens, otherwise facts per chunk of scenes then a
    /// cross-check. `scenes` are the scenes' own text.
    public static func coherence(
        screenplay: String, scenes: [String], locale: PromptLocale, projectContext: String = "", completer: any AiCompleter, now: Int,
        onPhase: @escaping @Sendable (AssistantPhase) -> Void = { _ in }
    ) async throws -> [Finding] {
        let system = inconsistencySystemPrompt(locale)
        var output = ""
        if approximateTokens(screenplay) <= 50_000 {
            onPhase(.step(.directPass))
            output = try await report(command: AiCommand.coherence, system: system, prompt: buildInconsistencyPrompt(screenplay: screenplay), projectContext: projectContext, completer: completer, now: now, onPhase: onPhase)
        } else {
            let chunks = chunkScenes(scenes)
            var facts: [String] = []
            for (index, chunk) in chunks.enumerated() {
                onPhase(.step(.factPass(index + 1, chunks.count)))
                facts.append(try await report(command: AiCommand.coherence, system: system, prompt: buildFactExtractionPrompt(screenplayChunk: chunk), projectContext: projectContext, completer: completer, now: now, onPhase: onPhase))
            }
            onPhase(.step(.crossCheck))
            output = try await report(command: AiCommand.coherence, system: system, prompt: buildFactCrossCheckPrompt(facts: facts.joined(separator: "\n")), projectContext: projectContext, completer: completer, now: now, onPhase: onPhase)
        }
        let items = parseInconsistencies(output, now: now)
        // An empty list is a valid answer only when the model said so explicitly.
        if items.isEmpty && !output.contains("\"items\":[]") { throw AssistantFailure.invalidResponse }
        return items
    }

    /// One character's voice (never chunked: judging a voice needs all of it at once).
    public static func voice(
        character: String, scenes: [SceneView], locale: PromptLocale, projectContext: String = "", completer: any AiCompleter, now: Int,
        onPhase: @escaping @Sendable (AssistantPhase) -> Void = { _ in }
    ) async throws -> [Finding] {
        let context = buildCharacterVoiceContext(scenes: scenes, characterName: character)
        if approximateTokens(context) > 50_000 { throw AssistantFailure.tooLong }
        let output = try await report(
            command: AiCommand.voice, system: voiceConsistencySystemPrompt(locale),
            prompt: buildVoiceConsistencyPrompt(characterName: character, context: context), projectContext: projectContext,
            completer: completer, now: now, onPhase: onPhase)
        return parseInconsistencies(output, now: now)
    }

    /// Structural repetitions of the script's shape.
    public static func repetitions(
        scenes: [SceneView], locale: PromptLocale, projectContext: String = "", completer: any AiCompleter, now: Int,
        onPhase: @escaping @Sendable (AssistantPhase) -> Void = { _ in }
    ) async throws -> [Finding] {
        let output = try await report(
            command: AiCommand.repetitions, system: structuralRepetitionSystemPrompt(locale),
            prompt: buildStructuralRepetitionPrompt(digest: buildSceneDigest(scenes)), projectContext: projectContext,
            completer: completer, now: now, onPhase: onPhase)
        return parseInconsistencies(output, now: now)
    }

    /// The prose fields of one bible sheet, drafted from the screenplay. Nothing to draft from is not asked.
    public static func bibleDraft(
        entry: BibleDraftSubject, scenes: [SceneView], kindLabel: String, projectContext: String = "", completer: any AiCompleter,
        onPhase: @escaping @Sendable (AssistantPhase) -> Void = { _ in }
    ) async throws -> OrderedMap<String> {
        let context = buildBibleContext(entry: entry, scenes: scenes)
        if context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw AssistantFailure.nothingToDraft }
        let fields = entry.kind.fields
        let output = try await completer.complete(
            ChatRequest(
                mode: .factual, systemPrompt: bibleSystemPrompt,
                messages: [ChatMessage(
                    .user,
                    ProjectContextBuilder.wrap(projectContext, around: buildBibleDraftPrompt(kind: kindLabel, name: entry.name, fields: fields, context: context)))],
                temperature: 0.2, reasoning: .disabled),
            command: AiCommand.bible, onEvent: { if case .reasoning = $0 { onPhase(.reasoning) } else if case .chunk = $0 { onPhase(.answering) } })
        return parseBibleDraft(output, allowed: fields)
    }
}

/// What a running command reports to the interface.
public enum AssistantPhase: Sendable, Equatable {
    public enum Step: Sendable, Equatable { case directPass, factPass(Int, Int), crossCheck }
    case waiting, reasoning, answering
    case step(Step)
}

// MARK: Ask prompts (new: no TypeScript counterpart)

public let askSystemPrompt = """
    You answer an author's question about a passage of a Fountain screenplay.
    Be concrete and brief. Answer in the language of the question. Do not rewrite the passage unless you are asked to.
    Reply in plain text, with no Markdown headings. You may quote the passage.
    """

public func buildAskPrompt(question: String, selection: String, sceneContext: String) -> String {
    """
    Question: \(question.trimmingCharacters(in: .whitespacesAndNewlines))

    <selection>
    \(selection)
    </selection>

    <scene>
    \(sceneContext)
    </scene>
    """
}

// MARK: Bible context (src/shared/bible/facts.ts `buildBibleContext`)

public struct BibleDraftSubject: Sendable {
    public var kind: BibleEntryKind
    public var name: String
    public var aliases: [String]
    public init(kind: BibleEntryKind, name: String, aliases: [String] = []) {
        self.kind = kind
        self.name = name
        self.aliases = aliases
    }
}

/// The passages of the screenplay that concern one sheet, each tagged `[number · heading]`.
public func buildBibleContext(entry: BibleDraftSubject, scenes: [SceneView], maxCharacters: Int = maxBibleContextCharacters) -> String {
    func upper(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    let covered = Set(([entry.name] + entry.aliases).map(upper))
    func speaks(_ e: Element) -> Bool { e.speaker.map { covered.contains(upper($0)) } ?? false }
    var chunks: [String] = []
    for scene in scenes {
        let tag = "[\(scene.number) · \(scene.heading)]"
        var lines: [String] = []
        switch entry.kind {
        case .character:
            if !scene.elements.contains(where: speaks) { continue }
            for e in scene.elements {
                if e.kind == .action { lines.append(e.text) } else if speaks(e) { lines.append("\(e.speaker ?? "") : \(e.text)") }
            }
        case .location:
            if !covered.contains(upper(scene.location)) { continue }
            for e in scene.elements where e.kind == .action { lines.append(e.text) }
        default:
            let wanted = entry.name.uppercased()
            for e in scene.elements where e.text.uppercased().contains(wanted) { lines.append(e.text) }
        }
        if !lines.isEmpty { chunks.append("\(tag)\n\(lines.joined(separator: "\n"))") }
    }
    // Truncated on a passage boundary; the first passage goes in whatever its length (an empty context makes a model invent).
    var context: [String] = []
    var length = 0
    for chunk in chunks {
        if !context.isEmpty && length + chunk.utf16.count > maxCharacters { break }
        context.append(chunk)
        length += chunk.utf16.count + 2
    }
    return context.joined(separator: "\n\n")
}

// MARK: Streamed rewrite preview

/// The variants of a `{"variants":["…"]}` answer that is still arriving: complete strings, then the one being
/// written. Lenient on purpose (it only drives a live preview; the final answer goes through the contract).
public func partialVariants(_ buffer: String) -> [String] {
    guard let key = buffer.range(of: "\"variants\"") else { return [] }
    let skipped = buffer[..<key.upperBound].unicodeScalars.count
    let scalars = Array(buffer.unicodeScalars).dropFirst(skipped)
    guard let bracket = scalars.firstIndex(of: "[") else { return [] }
    var i = scalars.index(after: bracket)
    var out: [String] = []
    while i < scalars.endIndex {
        guard let open = scalars[i...].firstIndex(of: "\"") else { break }
        i = scalars.index(after: open)
        var value = String.UnicodeScalarView()
        var closed = false
        scan: while i < scalars.endIndex {
            let c = scalars[i]
            if c == "\"" { closed = true; i = scalars.index(after: i); break scan }
            if c == "\\" {
                let next = scalars.index(after: i)
                guard next < scalars.endIndex else { i = next; break scan }
                switch scalars[next] {
                case "n": value.append("\n")
                case "t": value.append("\t")
                case "r": value.append("\r")
                case "b": value.append("\u{08}")
                case "f": value.append("\u{0C}")
                case "u":
                    let hexStart = scalars.index(after: next)
                    guard let hexEnd = scalars.index(hexStart, offsetBy: 4, limitedBy: scalars.endIndex) else { i = scalars.endIndex; break scan }
                    let hex = String(String.UnicodeScalarView(scalars[hexStart..<hexEnd]))
                    if let code = UInt32(hex, radix: 16), let u = Unicode.Scalar(code) { value.append(u) }
                    i = hexEnd
                    continue scan
                default: value.append(scalars[next])
                }
                i = scalars.index(after: next)
                continue
            }
            value.append(c)
            i = scalars.index(after: i)
        }
        out.append(String(value))
        if !closed { break }
    }
    return out
}
