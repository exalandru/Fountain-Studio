import FountainCore
import Foundation
import Testing

@testable import FountainAI

// Plan step 8: canon extraction. The model's facts are checked against the scripts (I-P7); a fact is recognised again by a
// key (reject remembered, accepted never re-proposed); the request carries the project context, the accepted facts of the
// sheets the chunk names (with ids) and the chunk labelled with its script path and scene headings. Stub answers only.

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

@Suite struct CanonExtractionTests {
    static let shop = UniverseScriptText(
        path: "Main/shop.fountain", name: "shop", text: """
            INT. RADIO REPAIR SHOP - NIGHT

            JONAS (30s, reading glasses) bends over a cracked 1970s set.

            JONAS
            Nine years, Mara.

            EXT. CROSSING - DAY

            MARA counts out loud when she is nervous.
            """)

    static let bible = BibleFile(entries: [
        BibleEntry(id: "b-jonas", kind: .character, name: "JONAS"),
        BibleEntry(id: "b-mara", kind: .character, name: "MARA", aliases: ["Maraudeuse"]),
    ])

    static func answer(_ facts: [String]) -> String { "{\"facts\":[\(facts.joined(separator: ","))]}" }

    static func fact(
        sheet: String = "JONAS", field: String = "role", statement: String, quote: String,
        scene: String = "INT. RADIO REPAIR SHOP - NIGHT", conflict: String? = nil
    ) -> String {
        let c = conflict.map { "\"\($0)\"" } ?? "null"
        return "{\"sheet\":\"\(sheet)\",\"field\":\"\(field)\",\"statement\":\"\(statement)\",\"quote\":\"\(quote)\",\"scene\":\"\(scene)\",\"conflictsWith\":\(c)}"
    }

    static func input(accepted: [CanonFact] = [], rejected: [String] = [], context: String = "") -> CanonExtractionInput {
        CanonExtractionInput(scripts: [shop], bible: bible, accepted: accepted, rejected: rejected, projectContext: context)
    }

    // MARK: Verification (I-P7)

    @Test func aFabricatedQuoteIsDroppedAndCountedAndARealOneBecomesAVerifiedProposal() async throws {
        let reply = Self.answer([
            Self.fact(statement: "Jonas repairs radios.", quote: "bends over a cracked 1970s set"),
            Self.fact(statement: "Jonas flies planes.", quote: "He pilots a Cessna over the sea."),
        ])
        let fake = Replies([reply])
        let result = try await CanonExtractor.run(Self.input(), completer: fake)
        #expect(result.droppedQuotes == 1 && result.proposals.count == 1)
        let p = result.proposals[0]
        #expect(p.sheetName == "JONAS" && p.field == "role" && p.text == "Jonas repairs radios." && p.conflictsWith == nil)
        // The source is what the SCRIPT says at the located range, not the model's words.
        #expect(p.sources == [SourceRef(script: "Main/shop.fountain", scene: "INT. RADIO REPAIR SHOP - NIGHT", quote: "bends over a cracked 1970s set")])
        #expect(fake.count == 1 && fake.requests[0].command == AiCommand.canon)
    }

    @Test func aQuoteFromAnotherSceneIsDroppedAndAShortenedQuoteShowsTheScriptsText() async throws {
        let reply = Self.answer([
            Self.fact(statement: "Mara counts.", quote: "counts out loud", scene: "INT. RADIO REPAIR SHOP - NIGHT"),
            Self.fact(sheet: "MARA", field: "voice", statement: "Mara counts when nervous.", quote: "MARA counts out loud when she is nervous. And then she sings.", scene: "EXT. CROSSING - DAY"),
        ])
        let result = try await CanonExtractor.run(Self.input(), completer: Replies([reply]))
        #expect(result.droppedQuotes == 1, "that quote lives in the other scene")
        #expect(result.proposals.count == 1)
        #expect(result.proposals[0].sources[0].quote.hasSuffix("when she is nervous."), "the script's own text, never the model's tail")
        #expect(!result.proposals[0].sources[0].quote.contains("sings"))
    }

    @Test func anUnknownFieldIsIgnoredAndAFactFieldIsKept() async throws {
        let reply = Self.answer([
            Self.fact(field: "hobby", statement: "Jonas collects radios.", quote: "bends over a cracked 1970s set"),
            Self.fact(field: "fact", statement: "Jonas is in his thirties.", quote: "JONAS (30s, reading glasses)"),
            "{\"sheet\":\"JONAS\",\"field\":\"role\"}", "7",
        ])
        let result = try await CanonExtractor.run(Self.input(), completer: Replies([reply]))
        #expect(result.proposals.map(\.field) == ["fact"])
        #expect(result.ignored == 3 && result.droppedQuotes == 0)
    }

    @Test func conflictsWithAKnownAcceptedFactIsKeptAndAnUnknownOneIsAPlainNewProposal() async throws {
        let old = CanonFact(id: "fact-old", sheet: "b-jonas", field: "role", text: "Jonas is a baker.")
        let reply = Self.answer([
            Self.fact(statement: "Jonas repairs radios.", quote: "bends over a cracked 1970s set", conflict: "fact-old"),
            Self.fact(sheet: "MARA", field: "voice", statement: "Mara counts.", quote: "counts out loud", scene: "EXT. CROSSING - DAY", conflict: "fact-ghost"),
        ])
        let result = try await CanonExtractor.run(Self.input(accepted: [old]), completer: Replies([reply]))
        #expect(result.proposals.map(\.conflictsWith) == ["fact-old", nil])
    }

    // MARK: Reject and Accept are remembered

    @Test func aRerunAfterARejectProposesNothingNewAndSoDoesARerunAfterAnAccept() async throws {
        let reply = Self.answer([Self.fact(statement: "Jonas repairs radios.", quote: "bends over a cracked 1970s set")])
        let first = try await CanonExtractor.run(Self.input(), completer: Replies([reply]))
        #expect(first.proposals.count == 1)
        // Rejected: the key of the proposal.
        let key = CanonKey.key(of: first.proposals[0], in: Self.bible)
        #expect(key.count == 64 && key.allSatisfy { "0123456789abcdef".contains($0) })
        let afterReject = try await CanonExtractor.run(Self.input(rejected: [key]), completer: Replies([reply]))
        #expect(afterReject.proposals.isEmpty && afterReject.duplicates == 1)
        // Accepted: the same statement, differently written, about the sheet's alias or name.
        let accepted = CanonFact(id: "f1", sheet: "b-jonas", field: "role", text: "jonas repairs  radios")
        let afterAccept = try await CanonExtractor.run(Self.input(accepted: [accepted]), completer: Replies([reply]))
        #expect(afterAccept.proposals.isEmpty && afterAccept.duplicates == 1)
        // Another statement is still proposed.
        let other = Self.answer([Self.fact(statement: "Jonas wears reading glasses.", quote: "reading glasses")])
        let again = try await CanonExtractor.run(Self.input(accepted: [accepted], rejected: [key]), completer: Replies([other]))
        #expect(again.proposals.count == 1)
    }

    @Test func twoEqualProposalsInOneRunAreOneAndAnAliasGivesTheSheetsKey() async throws {
        let reply = Self.answer([
            Self.fact(sheet: "Mara", field: "voice", statement: "Mara counts out loud.", quote: "counts out loud", scene: "EXT. CROSSING - DAY"),
            Self.fact(sheet: "Maraudeuse", field: "voice", statement: "mara counts out loud", quote: "counts out loud", scene: "EXT. CROSSING - DAY"),
        ])
        let result = try await CanonExtractor.run(Self.input(), completer: Replies([reply]))
        #expect(result.proposals.count == 1 && result.duplicates == 1)
        let named = CanonKey.key(sheetName: "MARA", field: "voice", statement: "Mara counts out loud.")
        #expect(CanonKey.key(of: result.proposals[0], in: Self.bible) == named)
        #expect(CanonKey.key(sheetName: "Éloïse", field: "role", statement: "Is there!") == CanonKey.key(sheetName: "eloise", field: "role", statement: "is  there"))
        #expect(CanonKey.key(sheetName: "a", field: "role", statement: "x") != CanonKey.key(sheetName: "a", field: "fears", statement: "x"))
    }

    // MARK: The request

    @Test func theRequestCarriesTheContextTheAcceptedFactsOfTheNamedSheetsAndTheLabelledChunk() async throws {
        let marked = CanonFact(id: "fact-jonas-1", sheet: "b-jonas", field: "role", text: "Jonas is a baker.")
        let elsewhere = CanonFact(id: "fact-elsewhere", sheet: "b-other", field: "role", text: "Somebody else.")
        let fake = Replies([Self.answer([])])
        let bible = BibleFile(entries: Self.bible.entries + [BibleEntry(id: "b-other", kind: .character, name: "OTHER")])
        let input = CanonExtractionInput(scripts: [Self.shop], bible: bible, accepted: [marked, elsewhere], rejected: [], projectContext: "[Brief]\nLogline: x")
        _ = try await CanonExtractor.run(input, completer: fake)
        let r = fake.requests[0]
        #expect(r.request.systemPrompt == canonSystemPrompt && r.request.mode == .factual && r.request.reasoning == .disabled)
        let message = try #require(r.request.messages.last?.content)
        #expect(message.hasPrefix("<project>\n[Brief]\nLogline: x\n</project>\n\n"))
        #expect(message.contains("[fact-jonas-1] JONAS · role: Jonas is a baker."))
        #expect(!message.contains("fact-elsewhere"), "OTHER is not named in the chunk")
        #expect(message.contains("<script path=\"Main/shop.fountain\">"))
        #expect(message.contains("Scenes: INT. RADIO REPAIR SHOP - NIGHT | EXT. CROSSING - DAY"))
        #expect(message.contains("JONAS (30s, reading glasses) bends over"))
    }

    @Test func aReplyThatIsNotTheShapeIsRepairedOnceThenFailsAndNothingIsReturned() async {
        let fake = Replies(["Here are some facts: Jonas repairs radios.", "Still prose."])
        await #expect(throws: AssistantFailure.invalidResponse) { _ = try await CanonExtractor.run(Self.input(), completer: fake) }
        #expect(fake.count == 2 && fake.requests[1].request.messages.last == ChatMessage(.user, canonRepairInstruction))
        let ok = Replies(["prose", Self.answer([Self.fact(statement: "Jonas repairs radios.", quote: "cracked 1970s set")])])
        let result = try? await CanonExtractor.run(Self.input(), completer: ok)
        #expect(result?.proposals.count == 1 && ok.count == 2)
    }

    // MARK: Chunks

    @Test func eachScriptIsItsOwnChunkAndABigScriptIsCutOnSceneBoundariesByTheExistingChunker() {
        var big = ""
        for i in 1...40 { big += "INT. ROOM \(i) - DAY\n\n" + String(repeating: "Dust settles on the shelves. ", count: 90) + "\n\n" }
        let scripts = [Self.shop, UniverseScriptText(path: "big.fountain", name: "big", text: big), UniverseScriptText(path: "bare.fountain", name: "bare", text: "no heading at all")]
        let chunks = CanonExtractor.chunks(of: scripts)
        #expect(chunks.first?.scriptPath == "Main/shop.fountain" && chunks[0].headings == ["INT. RADIO REPAIR SHOP - NIGHT", "EXT. CROSSING - DAY"])
        let bigChunks = chunks.filter { $0.scriptPath == "big.fountain" }
        #expect(bigChunks.count > 1)
        #expect(bigChunks.flatMap(\.headings) == (1...40).map { "INT. ROOM \($0) - DAY" }, "every scene exactly once, in order")
        #expect(bigChunks.allSatisfy { approximateTokens($0.text) <= 20_000 })
        #expect(!chunks.contains { $0.scriptPath == "bare.fountain" })
    }

    @Test func progressIsReportedPerChunkAndACancelledRunReturnsNothing() async throws {
        let big = (1...40).map { "INT. ROOM \($0) - DAY\n\n" + String(repeating: "Dust settles on the shelves. ", count: 90) }.joined(separator: "\n\n")
        let script = UniverseScriptText(path: "big.fountain", name: "big", text: big)
        let n = CanonExtractor.chunks(of: [script]).count
        let seen = Seen()
        let result = try await CanonExtractor.run(
            CanonExtractionInput(scripts: [script], bible: Self.bible, accepted: [], rejected: [], projectContext: ""),
            completer: Replies(Array(repeating: Self.answer([]), count: n)), progress: { i, c in seen.add(i, c) })
        #expect(seen.values == (1...n).map { [$0, n] } && result.chunks == n)
        let task = Task {
            try await CanonExtractor.run(
                CanonExtractionInput(scripts: [script], bible: Self.bible, accepted: [], rejected: [], projectContext: ""),
                completer: Replies(Array(repeating: Self.answer([]), count: n)))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    // MARK: Parser

    @Test func theParserIsStrictAndForgivesCaseOfTheFieldKey() throws {
        #expect(parseCanonFacts("Jonas repairs radios") == nil)
        #expect(parseCanonFacts("[]") == nil)
        #expect(parseCanonFacts("{\"items\":[]}") == nil)
        #expect(parseCanonFacts("{\"facts\":[]}") == CanonRawAnswer(facts: [], ignored: 0))
        let fenced = "```json\n" + Self.answer([Self.fact(field: " Role ", statement: "S.", quote: "q", conflict: "bad id!")]) + "\n```"
        let parsed = try #require(parseCanonFacts(fenced))
        #expect(parsed.facts.count == 1 && parsed.facts[0].field == "role" && parsed.facts[0].conflictsWith == nil)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[Int]] = []
    func add(_ i: Int, _ c: Int) { lock.lock(); list.append([i, c]); lock.unlock() }
    var values: [[Int]] { lock.lock(); defer { lock.unlock() }; return list }
}
