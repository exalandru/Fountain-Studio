import FountainCore
import Foundation
import Testing

@testable import FountainAI

private final class RecordingCompleter: AiCompleter, @unchecked Sendable {
    private let lock = NSLock()
    private var outputs: [String]
    private(set) var requests: [ChatRequest] = []
    init(_ outputs: [String]) { self.outputs = outputs }
    func complete(_ request: ChatRequest, command: String, onEvent: @escaping @Sendable (AiEvent) -> Void) async throws -> String {
        let next: String = { lock.lock(); defer { lock.unlock() }; requests.append(request); return outputs.isEmpty ? "" : outputs.removeFirst() }()
        onEvent(.chunk(next))
        return next
    }
}

private func scenes(_ text: String) -> [SceneView] { parseScreenplay(text).scenes.map(SceneView.init) }
private let script = "INT. CAFE - DAY\n\nJULIE\nHi.\n\nEXT. STREET - NIGHT\n\nMARC\nRun.\n"
private let ctx = "[Brief]\nLogline: L"
private func wrapped(_ prompt: String) -> String { "<project>\n\(ctx)\n</project>\n\n\(prompt)" }

/// Plan step 6: every command puts the project context (`ProjectContextBuilder.wrap`) before its own prompt, in the user
/// message of its request; with no context the request is exactly what it was.
@Suite struct ProjectContextInRequestsTests {
    @Test func synonyms() async throws {
        let plain = RecordingCompleter(["{\"suggestions\":[\"a\"]}"]), with = RecordingCompleter(["{\"suggestions\":[\"a\"]}"])
        _ = try await AssistantTasks.synonyms(word: "w", sceneContext: "s", completer: plain)
        _ = try await AssistantTasks.synonyms(word: "w", sceneContext: "s", projectContext: ctx, completer: with)
        #expect(plain.requests[0].messages == [ChatMessage(.user, buildSynonymPrompt(word: "w", sceneContext: "s"))])
        #expect(with.requests[0].messages == [ChatMessage(.user, wrapped(buildSynonymPrompt(word: "w", sceneContext: "s")))])
        #expect(with.requests[0].systemPrompt == synonymSystemPrompt, "the system prompt is untouched")
    }

    @Test func rewrite() async throws {
        let input = RewritePromptInput(selection: "Hi.", elementKind: "dialogue", speaker: "JULIE", tone: .neutral, customStyle: "")
        let r = RecordingCompleter(["{\"variants\":[\"A one.\",\"A two.\",\"A three.\"]}"])
        _ = try await AssistantTasks.rewrite(input: input, projectContext: ctx, completer: r)
        #expect(r.requests[0].messages == [ChatMessage(.user, wrapped(buildRewritePrompt(input)))])
    }

    @Test func names() async throws {
        let r = RecordingCompleter(["{\"suggestions\":[\"Odile\"]}"])
        _ = try await AssistantTasks.names(
            currentName: "JULIE", existingNames: ["MARC"], sceneContext: "s", style: .common, projectContext: ctx, spreadInitials: ["B", "K", "T"], completer: r)
        let prompt = buildCharacterNamesPrompt(currentName: "JULIE", existingNames: ["MARC"], sceneContext: "s", style: .common)
            + "\n\n" + buildNameSpreadInstruction(initials: ["B", "K", "T"])
        #expect(r.requests[0].messages == [ChatMessage(.user, wrapped(prompt))])
    }

    @Test func ask() async throws {
        let r = RecordingCompleter(["Because."])
        _ = try await AssistantTasks.ask(question: "Why?", selection: "Hi.", sceneContext: "s", projectContext: ctx, completer: r)
        #expect(r.requests[0].messages == [ChatMessage(.user, wrapped(buildAskPrompt(question: "Why?", selection: "Hi.", sceneContext: "s")))])
    }

    @Test func coherenceInOnePassAndInChunks() async throws {
        let one = RecordingCompleter(["{\"items\":[]}"])
        _ = try await AssistantTasks.coherence(screenplay: script, scenes: [], locale: .en, projectContext: ctx, completer: one, now: 1)
        #expect(one.requests[0].messages == [ChatMessage(.user, wrapped(buildInconsistencyPrompt(screenplay: script)))])
        // Over 50 000 tokens: every pass of the chunked analysis carries the context.
        let big = String(repeating: "x", count: 400_000)
        let chunked = RecordingCompleter(["facts one", "facts two", "facts three", "facts four", "{\"items\":[]}"])
        _ = try? await AssistantTasks.coherence(screenplay: big, scenes: [String(big.prefix(200_000)), String(big.suffix(200_000))], locale: .en, projectContext: ctx, completer: chunked, now: 1)
        #expect(chunked.requests.count >= 2)
        #expect(chunked.requests.allSatisfy { $0.messages.last?.content.hasPrefix("<project>\n\(ctx)\n</project>\n\n") == true })
    }

    @Test func voiceRepetitionsAndBibleDraft() async throws {
        let v = RecordingCompleter(["{\"items\":[]}"])
        _ = try await AssistantTasks.voice(character: "JULIE", scenes: scenes(script), locale: .en, projectContext: ctx, completer: v, now: 1)
        let voiceContext = buildCharacterVoiceContext(scenes: scenes(script), characterName: "JULIE")
        #expect(v.requests[0].messages == [ChatMessage(.user, wrapped(buildVoiceConsistencyPrompt(characterName: "JULIE", context: voiceContext)))])
        let rep = RecordingCompleter(["{\"items\":[]}"])
        _ = try await AssistantTasks.repetitions(scenes: scenes(script), locale: .en, projectContext: ctx, completer: rep, now: 1)
        #expect(rep.requests[0].messages == [ChatMessage(.user, wrapped(buildStructuralRepetitionPrompt(digest: buildSceneDigest(scenes(script)))))])
        let draft = RecordingCompleter(["{\"fields\":{\"role\":\"x\"}}"])
        let subject = BibleDraftSubject(kind: .character, name: "JULIE")
        _ = try await AssistantTasks.bibleDraft(entry: subject, scenes: scenes(script), kindLabel: "character", projectContext: ctx, completer: draft)
        let passages = buildBibleContext(entry: subject, scenes: scenes(script))
        #expect(draft.requests[0].messages == [ChatMessage(.user, wrapped(buildBibleDraftPrompt(kind: "character", name: "JULIE", fields: subject.kind.fields, context: passages)))])
        #expect(draft.requests[0].systemPrompt == bibleSystemPrompt)
    }

    @Test func theRepairRequestKeepsTheContextInTheFirstMessage() async throws {
        let r = RecordingCompleter(["not json", "{\"suggestions\":[\"a\"]}"])
        _ = try await AssistantTasks.synonyms(word: "w", sceneContext: "s", projectContext: ctx, completer: r)
        #expect(r.requests.count == 2 && r.requests[1].messages.count == 3)
        #expect(r.requests[1].messages[0] == ChatMessage(.user, wrapped(buildSynonymPrompt(word: "w", sceneContext: "s"))))
    }
}
