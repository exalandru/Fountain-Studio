import FountainCore
import Foundation
import Testing

@testable import FountainAI

// Plan step 7, I-P7: every citation of an answer is resolved against the CURRENT text of the cited script with the quote
// locator of the findings; unresolved ones are dropped, a claim left without a citation is dropped and counted. And the
// answer's JSON contract: one bounded repair, then an error, never a plain text shown as cited.

private final class Replies: AiCompleter, @unchecked Sendable {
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

@Suite struct UniverseVerificationTests {
    static let signal = UniverseScriptText(path: "The Last Signal.fountain", name: "The Last Signal", text: """
        INT. RADIO REPAIR SHOP - NIGHT

        Shelves of dead radios with paper tags.

        MARA
        The light. It’s   counting.

        EXT. ROOFTOP - SUNSET

        ADA
        Two long, three short. Only at sunset.

        INT. RADIO REPAIR SHOP - NIGHT

        JONAS
        Nobody hears it.
        """)
    static let episode = UniverseScriptText(path: "Spin-off/Static.fountain", name: "Static", text: """
        INT. KITCHEN - DAY

        Nora's radio won't turn off.
        """)
    static let scripts = [signal, episode]

    static func answer(_ script: String, _ scene: String, _ quote: String, claim: String = "A claim.") -> UniverseAnswer {
        UniverseAnswer(claims: [UniverseClaim(text: claim, citations: [UniverseCitation(script: script, scene: scene, quote: quote)])], notFound: false)
    }

    static func verify(_ a: UniverseAnswer, _ scripts: [UniverseScriptText] = scripts) -> VerifiedAnswer { UniverseVerification.verify(a, scripts: scripts) }

    @Test func anExactQuoteInTheCitedSceneIsKept() {
        let v = Self.verify(Self.answer("The Last Signal.fountain", "EXT. ROOFTOP - SUNSET", "Two long, three short."))
        #expect(v.dropped == 0 && !v.notFound)
        let c = v.claims[0].citations[0]
        #expect(c.quote == "Two long, three short.")
        #expect(c.scriptPath == "The Last Signal.fountain" && c.scriptName == "The Last Signal" && c.sceneNumber == "2")
        let text = Self.signal.text as NSString
        #expect(c.sceneOffset == text.range(of: "EXT. ROOFTOP - SUNSET").location)
        #expect(c.quoteOffset == text.range(of: "Two long, three short.").location, "a click goes to the quote, not the heading")
    }

    @Test func whitespaceCurlyQuotesCaseAndAccentsAreNormalised() {
        // The script holds a curly apostrophe and three spaces; the model typed a straight one and one space, in capitals.
        let v = Self.verify(Self.answer("The Last Signal.fountain", "int. radio repair shop - night", "THE LIGHT. IT'S COUNTING."))
        #expect(v.dropped == 0)
        // What the card shows is what the SCRIPT says, not what the model typed.
        #expect(v.claims[0].citations[0].quote == "The light. It’s counting.")
    }

    @Test func aQuoteInAnotherSceneThanTheCitedOneIsDropped() {
        let v = Self.verify(Self.answer("The Last Signal.fountain", "EXT. ROOFTOP - SUNSET", "The light. It’s counting."))
        #expect(v.claims.isEmpty && v.dropped == 1 && v.notFound)
    }

    @Test func aHeadingThatHeadsSeveralScenesTriesEachOne() {
        // The shop heading heads scenes 1 and 3; the quote is in the third.
        let v = Self.verify(Self.answer("The Last Signal.fountain", "INT. RADIO REPAIR SHOP - NIGHT", "Nobody hears it."))
        #expect(v.dropped == 0)
        #expect(v.claims[0].citations[0].sceneNumber == "3")
    }

    @Test func aQuoteThatIsNotInTheTextIsDroppedAndCounted() {
        let a = UniverseAnswer(
            claims: [
                UniverseClaim(text: "Real.", citations: [UniverseCitation(script: "The Last Signal.fountain", scene: "EXT. ROOFTOP - SUNSET", quote: "Only at sunset.")]),
                UniverseClaim(text: "Invented.", citations: [UniverseCitation(script: "The Last Signal.fountain", scene: "EXT. ROOFTOP - SUNSET", quote: "The pattern is a message from the sea.")]),
                UniverseClaim(text: "Nothing to rest on.", citations: []),
                UniverseClaim(text: "Empty quote.", citations: [UniverseCitation(script: "The Last Signal.fountain", scene: "EXT. ROOFTOP - SUNSET", quote: "  ")]),
            ], notFound: false)
        let v = Self.verify(a)
        #expect(v.claims.map(\.text) == ["Real."])
        #expect(v.dropped == 3 && !v.notFound)
    }

    @Test func aClaimKeepsOnlyItsResolvableCitations() {
        let a = UniverseAnswer(claims: [UniverseClaim(text: "Two sources.", citations: [
            UniverseCitation(script: "The Last Signal.fountain", scene: "EXT. ROOFTOP - SUNSET", quote: "Only at sunset."),
            UniverseCitation(script: "The Last Signal.fountain", scene: "EXT. ROOFTOP - SUNSET", quote: "made up words here"),
        ])], notFound: false)
        let v = Self.verify(a)
        #expect(v.dropped == 0 && v.claims[0].citations.count == 1)
    }

    @Test func aMovedScriptIsFoundByItsFileNameWhenThereIsOneCandidate() {
        // The model cites the old path; the script now sits in a collection.
        let moved = UniverseScriptText(path: "Spin-off/The Last Signal.fountain", name: "The Last Signal", text: Self.signal.text)
        let v = Self.verify(Self.answer("The Last Signal.fountain", "EXT. ROOFTOP - SUNSET", "Only at sunset."), [moved, Self.episode])
        #expect(v.dropped == 0)
        #expect(v.claims[0].citations[0].scriptPath == "Spin-off/The Last Signal.fountain")
        // The script's name without a path or an extension is understood the same way.
        #expect(Self.verify(Self.answer("The Last Signal", "EXT. ROOFTOP - SUNSET", "Only at sunset."), [moved, Self.episode]).dropped == 0)
    }

    @Test func anAmbiguousFileNameIsDropped() {
        let twin = UniverseScriptText(path: "Spin-off/The Last Signal.fountain", name: "The Last Signal", text: Self.signal.text)
        let a = Self.answer("Old/The Last Signal.fountain", "EXT. ROOFTOP - SUNSET", "Only at sunset.")
        #expect(Self.verify(a, [twin, UniverseScriptText(path: "Other/The Last Signal.fountain", name: "The Last Signal", text: Self.signal.text)]).dropped == 1)
        // An exact path wins over the file name rule even when two scripts share the name.
        let exact = Self.answer("Spin-off/The Last Signal.fountain", "EXT. ROOFTOP - SUNSET", "Only at sunset.")
        #expect(Self.verify(exact, [twin, UniverseScriptText(path: "Other/The Last Signal.fountain", name: "The Last Signal", text: Self.signal.text)]).dropped == 0)
        // No such script at all.
        #expect(Self.verify(Self.answer("Nowhere.fountain", "EXT. ROOFTOP - SUNSET", "Only at sunset.")).dropped == 1)
    }

    @Test func theCurrentTextDecides() {
        // The same answer, verified against a script that was edited since: the quote is gone, the claim is dropped.
        let a = Self.answer("The Last Signal.fountain", "EXT. ROOFTOP - SUNSET", "Only at sunset.")
        #expect(Self.verify(a).dropped == 0)
        let edited = Self.signal.withText(Self.signal.text.replacingOccurrences(of: "Only at sunset.", with: "Only at dusk."))
        #expect(Self.verify(a, [edited, Self.episode]).dropped == 1)
    }

    @Test func notFoundFollowsTheModelOrTheLackOfASurvivor() {
        #expect(Self.verify(UniverseAnswer(claims: [], notFound: true)).notFound)
        #expect(Self.verify(UniverseAnswer(claims: [], notFound: false)).notFound, "no claim: nothing found")
        var kept = Self.answer("The Last Signal.fountain", "EXT. ROOFTOP - SUNSET", "Only at sunset.")
        kept.notFound = true
        #expect(Self.verify(kept).notFound && Self.verify(kept).claims.count == 1, "partial answer: the claim stays, the line says what is missing")
    }

    // MARK: JSON contract

    static let good = """
        {"claims":[{"text":"Ada hears it at sunset.","citations":[{"script":"The Last Signal.fountain","scene":"EXT. ROOFTOP - SUNSET","quote":"Only at sunset."}]}],"notFound":false}
        """

    @Test func theParserReadsTheShapeAndRefusesProse() throws {
        let a = try #require(parseUniverseAnswer(Self.good))
        #expect(a.claims.count == 1 && a.claims[0].citations.count == 1 && !a.notFound)
        #expect(parseUniverseAnswer("```json\n" + Self.good + "\n```") == a)
        #expect(parseUniverseAnswer("Ada hears it at sunset, in The Last Signal.") == nil)
        #expect(parseUniverseAnswer("[]") == nil)
        #expect(parseUniverseAnswer("{\"items\":[]}") == nil)
        #expect(parseUniverseAnswer("{\"notFound\":true}") == UniverseAnswer(claims: [], notFound: true))
        // Malformed claims and citations are left out, not guessed.
        let partial = try #require(parseUniverseAnswer("{\"claims\":[{\"text\":\"\"},{\"text\":\"x\",\"citations\":[{\"script\":\"a\"},3]},5]}"))
        #expect(partial.claims == [UniverseClaim(text: "x", citations: [])])
    }

    @Test func aGoodAnswerIsOneRequestWithTheContextAndThePassages() async throws {
        let fake = Replies([Self.good])
        let out = try await AssistantTasks.universe(
            question: "Who hears it?", passages: ["[a · a · H]\nBody"], projectContext: "[Brief]\nLogline: x", completer: fake)
        #expect(out.claims.count == 1 && fake.count == 1)
        let r = fake.requests[0]
        #expect(r.command == AiCommand.universe)
        #expect(r.request.systemPrompt == universeSystemPrompt)
        #expect(r.request.messages == [ChatMessage(.user, ProjectContextBuilder.wrap("[Brief]\nLogline: x", around: buildUniversePrompt(question: "Who hears it?", passages: ["[a · a · H]\nBody"])))])
        #expect(r.request.reasoning == .disabled && r.request.mode == .factual)
    }

    @Test func plainTextIsRepairedOnceThenRefused() async {
        let fake = Replies(["Ada hears it at sunset.", "I am sorry, here is the answer in prose."])
        await #expect(throws: AssistantFailure.invalidResponse) {
            _ = try await AssistantTasks.universe(question: "q", passages: ["p"], completer: fake)
        }
        #expect(fake.count == 2, "one repair, no third request")
        #expect(fake.requests[1].request.messages.last == ChatMessage(.user, universeRepairInstruction))
        // The repair works when the second answer is the shape.
        let again = Replies(["prose", Self.good])
        let out = try? await AssistantTasks.universe(question: "q", passages: ["p"], completer: again)
        #expect(out?.claims.count == 1 && again.count == 2)
    }
}

extension UniverseScriptText {
    func withText(_ text: String) -> UniverseScriptText { UniverseScriptText(path: path, name: name, text: text) }
}
