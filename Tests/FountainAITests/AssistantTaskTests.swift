import FountainCore
import Foundation
import Testing

@testable import FountainAI

// The assistant's commands over a fake completer: prompts, repair, chunking, refusals. No transport at all.

private final class FakeCompleter: AiCompleter, @unchecked Sendable {
    private let lock = NSLock()
    private var outputs: [String]
    private(set) var requests: [(request: ChatRequest, command: String)] = []

    init(_ outputs: [String]) { self.outputs = outputs }

    func complete(_ request: ChatRequest, command: String, onEvent: @escaping @Sendable (AiEvent) -> Void) async throws -> String {
        let next: String = {
            lock.lock(); defer { lock.unlock() }
            requests.append((request, command))
            return outputs.isEmpty ? "" : outputs.removeFirst()
        }()
        onEvent(.chunk(next))
        return next
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
}

private func scenes(_ text: String) -> [SceneView] { parseScreenplay(text).scenes.map(SceneView.init) }

private let valid = "{\"suggestions\":[\"countless points\",\"a sea of pixels\",\"countless points\"]}"

@Suite struct AssistantTaskTests {
    @Test func synonymsAreAskedOnceWhenTheAnswerIsUsable() async throws {
        let fake = FakeCompleter([valid])
        let out = try await AssistantTasks.synonyms(word: "billions of dots", sceneContext: "A place made of light.", completer: fake)
        #expect(out == ["countless points", "a sea of pixels"])
        #expect(fake.count == 1)
        let r = fake.requests[0]
        #expect(r.command == AiCommand.synonyms)
        #expect(r.request.systemPrompt == synonymSystemPrompt)
        #expect(r.request.messages == [ChatMessage(.user, buildSynonymPrompt(word: "billions of dots", sceneContext: "A place made of light."))])
        #expect(r.request.reasoning == .disabled && r.request.temperature == 0.7 && r.request.mode == .creative)
    }

    @Test func aMalformedAnswerIsRepairedOnceWithTheModelsOwnWordsCutTo4000() async throws {
        let long = String(repeating: "blah ", count: 2_000)
        let fake = FakeCompleter([long, valid])
        let out = try await AssistantTasks.synonyms(word: "w", sceneContext: "c", completer: fake)
        #expect(out.count == 2)
        #expect(fake.count == 2)
        let repair = fake.requests[1].request.messages
        #expect(repair.count == 3)
        #expect(repair[1].role == .assistant && repair[1].content.utf16.count == 4_000)
        #expect(repair[2] == ChatMessage(.user, synonymRepairInstruction))
        // The wire text of the constant is the TypeScript one.
        #expect(synonymRepairInstruction.hasPrefix("Your previous reply was not valid for this task.\nReturn only a JSON object {\"suggestions\":[\"...\"]} with at most ten synonym"))
    }

    @Test func twoBadAnswersEndInAnInvalidResponseAndNoThirdRequest() async {
        let fake = FakeCompleter(["no", "still no", valid])
        await #expect(throws: AssistantFailure.invalidResponse) { _ = try await AssistantTasks.synonyms(word: "w", sceneContext: "c", completer: fake) }
        #expect(fake.count == 2)
    }

    @Test func aRewriteThatInventsAHeadingIsRepairedThenAccepted() async throws {
        let selection = "Un ciel immense, cuivré."
        let bad = "{\"variants\":[\"INT. CIEL - JOUR\",\"b\",\"c\"]}"
        let good = "{\"variants\":[\"Un ciel démesuré.\",\"Un ciel de cuivre.\",\"Un vaste ciel cuivré.\"]}"
        let fake = FakeCompleter([bad, good])
        let input = RewritePromptInput(selection: selection, elementKind: "action", speaker: nil, tone: .neutral, customStyle: "")
        let out = try await AssistantTasks.rewrite(input: input, completer: fake)
        #expect(out.count == 3)
        #expect(fake.count == 2)
        #expect(fake.requests[0].request.systemPrompt == rewriteSystemPrompt)
        #expect(fake.requests[0].request.temperature == 0.8)
        #expect(fake.requests[1].request.messages[2] == ChatMessage(.user, rewriteRepairInstruction))
    }

    @Test func nameIdeasAreBoundedAndRepaired() async throws {
        let fake = FakeCompleter(["prose", "{\"suggestions\":[\"Marguerite\",\"Odile\"]}"])
        let out = try await AssistantTasks.names(currentName: "MARA", existingNames: ["JONAS"], sceneContext: "ctx", style: .common, completer: fake)
        #expect(out == ["Marguerite", "Odile"])
        #expect(fake.requests[0].request.temperature == 0.9)
    }

    @Test func nameIdeasLoseStockAndUsedNamesAndEndWithTheDrawnSpread() async throws {
        let fake = FakeCompleter(["{\"suggestions\":[\"Elias Varga\",\"ÉLARA\",\"Jonas Weber\",\"Mara-Lou\",\"Marabel Quist\",\"Odile\"]}"])
        let out = try await AssistantTasks.names(
            currentName: "MARA", existingNames: ["JONAS"], sceneContext: "ctx", style: .creative, spreadInitials: ["D", "G", "S"], completer: fake)
        #expect(out == ["Marabel Quist", "Odile"])
        #expect(fake.count == 1)
        let prompt = fake.requests[0].request.messages[0].content
        #expect(prompt.hasSuffix(buildNameSpreadInstruction(initials: ["D", "G", "S"])) && prompt.contains("letters: D, G, S"))
        #expect(fake.requests[0].request.systemPrompt == characterNamesSystemPrompt)
    }

    @Test func anAnswerOfStockNamesOnlyIsRepairedOnce() async throws {
        let fake = FakeCompleter(["{\"suggestions\":[\"Elias\",\"Mira Vale\"]}", "{\"suggestions\":[\"Bertille Gaudin\"]}"])
        let out = try await AssistantTasks.names(currentName: "X", existingNames: [], sceneContext: "ctx", style: .common, completer: fake)
        #expect(out == ["Bertille Gaudin"])
        #expect(fake.count == 2)
        #expect(fake.requests[1].request.messages[2] == ChatMessage(.user, nameRepairInstruction))
    }

    @Test func askSendsOneQuestionOnTheProfilesOwnReasoningAndTrimsTheAnswer() async throws {
        let fake = FakeCompleter(["  It repeats the opening image.\n"])
        let out = try await AssistantTasks.ask(question: "  Why does this feel flat? ", selection: "She walks.", sceneContext: "INT. ROOM", completer: fake)
        #expect(out == "It repeats the opening image.")
        let r = fake.requests[0]
        #expect(r.command == AiCommand.ask && r.request.reasoning == .profile)
        let prompt = r.request.messages[0].content
        #expect(prompt.hasPrefix("Question: Why does this feel flat?\n"))
        #expect(prompt.contains("<selection>\nShe walks.\n</selection>") && prompt.contains("<scene>\nINT. ROOM\n</scene>"))
    }

    @Test func coherenceOfAShortScriptIsOnePass() async throws {
        let answer = "{\"items\":[{\"type\":\"continuity\",\"severity\":\"major\",\"description\":\"Julia is in two places.\",\"references\":[{\"sceneNumber\":\"2\",\"heading\":\"INT. WHITE ROOM\",\"quote\":\"Julia comes\"}],\"suggestion\":\"Fix.\"}]}"
        let fake = FakeCompleter([answer])
        let items = try await AssistantTasks.coherence(screenplay: "INT. A - DAY\n\nHi.", scenes: ["INT. A - DAY\n\nHi."], locale: .en, completer: fake, now: 1_800_000_000_000)
        #expect(items.count == 1 && items[0].severity == .major && items[0].references[0].sceneNumber == "2")
        #expect(fake.count == 1)
        #expect(fake.requests[0].request.systemPrompt == inconsistencySystemPrompt(.en))
        #expect(fake.requests[0].request.temperature == 0.2 && fake.requests[0].request.mode == .factual && fake.requests[0].request.reasoning == .profile)
    }

    @Test func aLongScriptIsReadInChunksThenCrossChecked() async throws {
        let scene = "INT. ROOM - DAY\n\n" + String(repeating: "Mara walks across the room slowly. ", count: 200)
        let all = Array(repeating: scene, count: 40)
        let screenplay = all.joined(separator: "\n\n")
        #expect(approximateTokens(screenplay) > 50_000)
        let chunks = chunkScenes(all).count
        #expect(chunks > 1)
        let fake = FakeCompleter(Array(repeating: "fact", count: chunks) + ["{\"items\":[]}"])
        let phases = PhaseLog()
        let items = try await AssistantTasks.coherence(screenplay: screenplay, scenes: all, locale: .fr, completer: fake, now: 1, onPhase: { phases.add($0) })
        #expect(items.isEmpty)
        #expect(fake.count == chunks + 1)
        #expect(fake.requests.last!.request.messages[0].content.contains("fact\nfact"))
        #expect(phases.all.contains(.step(.crossCheck)) && phases.all.contains(.step(.factPass(1, chunks))))
    }

    @Test func anEmptyListIsOnlyValidWhenTheModelSaidSo() async throws {
        let said = FakeCompleter(["{\"items\":[]}"])
        #expect(try await AssistantTasks.coherence(screenplay: "x", scenes: ["x"], locale: .en, completer: said, now: 1).isEmpty)
        let babble = FakeCompleter(["I found nothing wrong."])
        await #expect(throws: AssistantFailure.invalidResponse) {
            _ = try await AssistantTasks.coherence(screenplay: "x", scenes: ["x"], locale: .en, completer: babble, now: 1)
        }
    }

    @Test func aVoiceAnalysisIsNeverChunkedAndRefusesWhatIsTooLong() async throws {
        let small = scenes("INT. ROOM - DAY\n\nADA\nHello there.\n\nJONAS\nHi.\n")
        let fake = FakeCompleter(["{\"items\":[]}"])
        _ = try await AssistantTasks.voice(character: "ADA", scenes: small, locale: .en, completer: fake, now: 1)
        #expect(fake.count == 1)
        #expect(fake.requests[0].request.messages[0].content.contains("ADA"))
        let huge = scenes("INT. ROOM - DAY\n\nADA\n" + String(repeating: "word ", count: 50_000) + "\n")
        let refusing = FakeCompleter([])
        await #expect(throws: AssistantFailure.tooLong) { _ = try await AssistantTasks.voice(character: "ADA", scenes: huge, locale: .en, completer: refusing, now: 1) }
        #expect(refusing.count == 0)
    }

    @Test func repetitionsSendTheSceneDigest() async throws {
        let s = scenes("INT. ROOM - DAY\n\nMara waits.\n\nEXT. STREET - NIGHT\n\nMara waits.\n")
        let fake = FakeCompleter(["{\"items\":[]}"])
        _ = try await AssistantTasks.repetitions(scenes: s, locale: .fr, completer: fake, now: 1)
        #expect(fake.requests[0].request.messages[0].content == buildStructuralRepetitionPrompt(digest: buildSceneDigest(s)))
        #expect(fake.requests[0].request.systemPrompt == structuralRepetitionSystemPrompt(.fr))
    }

    @Test func aBibleDraftIsNotAskedWhenThereIsNothingToDraftFrom() async {
        let s = scenes("INT. ROOM - DAY\n\nMara waits.\n\nMARA\nHello.\n")
        let fake = FakeCompleter([])
        await #expect(throws: AssistantFailure.nothingToDraft) {
            _ = try await AssistantTasks.bibleDraft(entry: BibleDraftSubject(kind: .character, name: "NOBODY"), scenes: s, kindLabel: "character", completer: fake)
        }
        #expect(fake.count == 0)
    }

    @Test func aBibleDraftKeepsOnlyTheAskedFieldsAndTurnsReasoningOff() async throws {
        let s = scenes("INT. ROOM - DAY\n\nMara waits.\n\nMARA\nHello.\n")
        let fake = FakeCompleter(["```json\n{\"fields\":{\"role\":\"Courier.\",\"wants\":\"  \",\"bogus\":\"x\"}}\n```"])
        let out = try await AssistantTasks.bibleDraft(entry: BibleDraftSubject(kind: .character, name: "Mara"), scenes: s, kindLabel: "character", completer: fake)
        #expect(out.entries.map(\.key) == ["role"] && out["role"] == "Courier.")
        #expect(fake.requests[0].request.reasoning == .disabled && fake.requests[0].request.systemPrompt == bibleSystemPrompt)
    }

    @Test func aCancelledTaskStopsBetweenTheTwoRequests() async {
        final class Slow: AiCompleter, @unchecked Sendable {
            func complete(_ request: ChatRequest, command: String, onEvent: @escaping @Sendable (AiEvent) -> Void) async throws -> String {
                try await Task.sleep(for: .milliseconds(200))
                return "bad"
            }
        }
        let task = Task { try await AssistantTasks.synonyms(word: "w", sceneContext: "c", completer: Slow()) }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        guard case .failure = await task.result else { Issue.record("expected a cancellation"); return }
    }

    @Test func theServiceRefusesToSendWithoutAKeyWhereOneIsRequired() async {
        let stub = StubTransport { _, _ in .sse("") }
        let suite = "io.fountainstudio.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = AiService(client: AiClient(transport: stub), profiles: AiProfileStore(defaults: defaults), keys: AiKeys(store: MemoryKeyStore()))
        let error = await #expect(throws: AiError.self) {
            _ = try await service.complete(ChatRequest(mode: .factual, systemPrompt: "s", messages: [ChatMessage(.user, "u")]), command: "t", onEvent: { _ in })
        }
        #expect(error?.code == .unauthorized)
        #expect(stub.requests.isEmpty)
    }
}

private final class PhaseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AssistantPhase] = []
    func add(_ p: AssistantPhase) { lock.lock(); items.append(p); lock.unlock() }
    var all: [AssistantPhase] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite struct AssistantContextTests {
    @Test func bibleContextMatchesTypeScript() throws {
        let golden = try Wire.load("bible-context").objectValue!
        let url = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/\(golden["fixture"]!.stringValue!)")
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        let all = parseScreenplay(text).scenes.map(SceneView.init)
        let entries = golden["entries"]!.arrayValue!
        #expect(entries.count > 10)
        for item in entries {
            let o = item.objectValue!
            let subject = BibleDraftSubject(
                kind: BibleEntryKind(rawValue: o["kind"]!.stringValue!)!, name: o["name"]!.stringValue!,
                aliases: o["aliases"]!.arrayValue!.map { $0.stringValue! })
            let actual = buildBibleContext(entry: subject, scenes: all, maxCharacters: Int(o["max"]!.numberValue!))
            #expect(actual == o["context"]!.stringValue!, "bible context \(subject.kind) \(subject.name) max \(o["max"]!.numberValue!)")
        }
    }

    @Test func partialVariantsFollowAnAnswerThatIsStillArriving() {
        #expect(partialVariants("") == [])
        #expect(partialVariants("{\"vari") == [])
        #expect(partialVariants("{\"variants\":[") == [])
        #expect(partialVariants("{\"variants\":[\"Un ci") == ["Un ci"])
        #expect(partialVariants("{\"variants\":[\"Un ciel\",\"Deux \\\"ci") == ["Un ciel", "Deux \"ci"])
        #expect(partialVariants("{\"variants\":[\"a\\nb\\u00e9\\\\\",\"c\"]}") == ["a\nbé\\", "c"])
        #expect(partialVariants("{\"variants\":[\"cut escape \\") == ["cut escape "])
        #expect(partialVariants("{\"variants\":[\"cut unicode \\u00") == ["cut unicode "])
        #expect(partialVariants("  {\"variants\" : [ \"é😀\" ] }") == ["é😀"])
    }

    @Test func findingsLinkToTheirPassage() {
        let text = "INT. WHITE ROOM - DAY\n\nJulia comes for the man. She says “Again, again.”\n\nEXT. STREET - DAY\n\nMara waits, in the rain.\n" as NSString
        let heading2 = text.range(of: "EXT. STREET")
        let scenes = [
            SceneSpan(number: "1", heading: "INT. WHITE ROOM - DAY", range: NSRange(location: 0, length: heading2.location)),
            SceneSpan(number: "2", heading: "EXT. STREET - DAY", range: NSRange(location: heading2.location, length: text.length - heading2.location)),
        ]
        func at(_ r: LocatedReference?) -> String? { r.map { text.substring(with: $0.range) } }
        let exact = locate(reference: FindingReference(sceneNumber: "2", heading: "", quote: "Mara waits, in the rain."), scenes: scenes, text: text)
        #expect(at(exact) == "Mara waits, in the rain." && exact?.quoteFound == true)
        // Straight quotes for curly ones, other case, collapsed spacing.
        let folded = locate(reference: FindingReference(sceneNumber: "1", heading: "", quote: "she says \"again,   again.\""), scenes: scenes, text: text)
        #expect(at(folded) == "She says “Again, again.”" && folded?.quoteFound == true)
        // A quote cut with an ellipsis.
        let cut = locate(reference: FindingReference(sceneNumber: "2", heading: "", quote: "Mara waits, in the… and more"), scenes: scenes, text: text)
        #expect(cut?.quoteFound == true && at(cut)?.hasPrefix("Mara waits, in the") == true)
        // Not found: the scene's heading line. The scene is found by heading when its number moved.
        let none = locate(reference: FindingReference(sceneNumber: "9", heading: "ext. street - day", quote: "never said"), scenes: scenes, text: text)
        #expect(at(none) == "EXT. STREET - DAY" && none?.quoteFound == false)
        #expect(locate(reference: FindingReference(sceneNumber: "9", heading: "elsewhere", quote: "x"), scenes: scenes, text: text) == nil)
    }
}
