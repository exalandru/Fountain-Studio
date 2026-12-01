import FountainCore
import Foundation
import Testing

@testable import FountainAI

// Plan step 9: the sparring partner. JSON only; an item is ONE line (over 300 units or holding a line break it is DROPPED and
// counted, never cut); a contradiction keeps only the citations the scripts back (I-P7); a reply that is not the JSON shape is
// repaired once, then it is an error, never shown as prose. Stub answers only.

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

@Suite struct SparringTests {
    static let shop = UniverseScriptText(
        path: "Main/shop.fountain", name: "shop", text: """
            INT. RADIO REPAIR SHOP - NIGHT

            JONAS bends over a cracked 1970s set.

            JONAS
            Nine years, Mara.

            EXT. CROSSING - DAY

            MARA counts out loud when she is nervous.
            """)

    static let card = SparringCard(text: "What if Jonas never met Mara?", kind: .whatIf, sheetNames: ["JONAS"], collection: "Spin-off")

    static func items(_ texts: [String], citations: String = "[]") -> String {
        "{\"items\":[" + texts.map { "{\"text\":\(compactJSON(.string($0))),\"citations\":\(citations)}" }.joined(separator: ",") + "]}"
    }

    static func input(_ kind: SparringKind, facts: [SparringFact] = [], context: String = "") -> SparringInput {
        SparringInput(kind: kind, card: card, facts: facts, scripts: [shop], projectContext: context)
    }

    // MARK: The parser (a table)

    @Test func theParserKeepsOneLineItemsAndRefusesEverythingElse() {
        let exactly300 = String(repeating: "a", count: 300)
        let over = String(repeating: "a", count: 301)
        let astral = String(repeating: "😀", count: 151)  // 302 UTF-16 units
        let table: [(String, Int, Int, Int)] = [
            // (reply, kept, tooLong, ignored)
            (Self.items(["One?", "Two?"]), 2, 0, 0),
            (Self.items([exactly300]), 1, 0, 0),
            (Self.items([over]), 0, 1, 0),
            (Self.items([astral]), 0, 1, 0),
            (Self.items(["Line one\nline two", "Fine?"]), 1, 1, 0),
            (Self.items(["Carriage\rreturn", "Separator\u{2028}here"]), 0, 2, 0),
            (Self.items(["  padded?  \n"]), 1, 0, 0),
            ("{\"items\":[{\"text\":\"Ok?\"},{\"nope\":1},\"a string\",{\"text\":\"\"}]}", 1, 0, 3),
            ("```json\n" + Self.items(["Fenced?"]) + "\n```", 1, 0, 0),
            ("{\"items\":[]}", 0, 0, 0),
        ]
        for (reply, kept, tooLong, ignored) in table {
            let answer = parseSparringItems(reply)
            #expect(answer?.items.count == kept && answer?.tooLong == tooLong && answer?.ignored == ignored, "\(reply.prefix(60))")
        }
        // Not the shape: prose, an array, another object, a list in which nothing is an item.
        for reply in [
            "Here are some questions: who is Jonas?", "[\"a\",\"b\"]", "{\"questions\":[\"a\"]}", "{\"items\":\"a\"}", "{\"items\":[\"a\",\"b\"]}", "",
        ] {
            #expect(parseSparringItems(reply) == nil, "\(reply)")
        }
    }

    @Test func theListIsCappedAtFiftyItemsAndACitationNeedsItsThreeStrings() throws {
        let many = parseSparringItems(Self.items((1...80).map { "Question \($0)?" }))
        #expect(many?.items.count == maxSparringItems && many?.items.first?.text == "Question 1?")
        let cited = try #require(parseSparringItems(
            "{\"items\":[{\"text\":\"X\",\"citations\":[{\"script\":\"a\",\"scene\":\"b\",\"quote\":\"c\"},{\"script\":\"a\",\"scene\":\"b\"},\"x\"]}]}"))
        #expect(cited.items[0].citations == [UniverseCitation(script: "a", scene: "b", quote: "c")])
    }

    // MARK: A run

    @Test func questionsAndOptionsAreOneRequestEachAndCarryNoCitation() async throws {
        for kind in [SparringKind.questions, .options] {
            let fake = Replies([Self.items(["Why?", "Who?", "When?"], citations: "[{\"script\":\"Main/shop.fountain\",\"scene\":\"EXT. CROSSING - DAY\",\"quote\":\"counts out loud\"}]")])
            let result = try await Sparring.run(Self.input(kind, context: "[Brief]\nLogline: L"), completer: fake)
            #expect(result.items.map(\.text) == ["Why?", "Who?", "When?"] && result.items.allSatisfy { $0.sources.isEmpty }, "no citation for \(kind)")
            #expect(fake.count == 1 && fake.requests[0].command == AiCommand.sparring)
            let user = try #require(fake.requests[0].request.messages.last?.content)
            #expect(user.hasPrefix("<project>\n[Brief]\nLogline: L\n</project>\n\n<idea kind=\"what-if\" sheets=\"JONAS\" collection=\"Spin-off\">"))
            #expect(user.contains("What if Jonas never met Mara?") && !user.contains("<canon>"), "the canon goes to contradictions only")
            #expect(fake.requests[0].request.systemPrompt == sparringSystemPrompt(kind))
        }
    }

    @Test func aTooLongItemIsDroppedAndCounted() async throws {
        let long = String(repeating: "x", count: 301)
        let fake = Replies([Self.items(["Short?", long, "Two\nlines", "Ok?"])])
        let result = try await Sparring.run(Self.input(.questions), completer: fake)
        #expect(result.items.map(\.text) == ["Short?", "Ok?"] && result.tooLong == 2 && result.uncited == 0)
    }

    @Test func aContradictionWithAFabricatedQuoteIsDroppedAndACountedRealOneIsKept() async throws {
        let facts = [SparringFact(
            id: "fact-1", sheet: "JONAS", field: "background", text: "Jonas has known Mara for nine years.",
            sources: [SourceRef(script: "Main/shop.fountain", scene: "INT. RADIO REPAIR SHOP - NIGHT", quote: "Nine years, Mara.")])]
        func cite(_ quote: String, scene: String = "INT. RADIO REPAIR SHOP - NIGHT") -> String {
            "[{\"script\":\"Main/shop.fountain\",\"scene\":\"\(scene)\",\"quote\":\"\(quote)\"}]"
        }
        let reply = "{\"items\":["
            + "{\"text\":\"They have known each other for years, so they met.\",\"citations\":\(cite("Nine years, Mara."))},"
            + "{\"text\":\"Jonas flies planes.\",\"citations\":\(cite("He pilots a Cessna over the sea."))},"
            + "{\"text\":\"No citation at all.\",\"citations\":[]},"
            + "{\"text\":\"Right quote, wrong scene.\",\"citations\":\(cite("Nine years, Mara.", scene: "EXT. CROSSING - DAY"))},"
            + "{\"text\":\"One good, one bad.\",\"citations\":[{\"script\":\"shop\",\"scene\":\"INT. RADIO REPAIR SHOP - NIGHT\",\"quote\":\"cracked 1970s set\"},{\"script\":\"x\",\"scene\":\"y\",\"quote\":\"z\"}]}"
            + "]}"
        let fake = Replies([reply])
        let result = try await Sparring.run(Self.input(.contradictions, facts: facts), completer: fake)
        #expect(result.items.map(\.text) == ["They have known each other for years, so they met.", "One good, one bad."])
        #expect(result.uncited == 3 && result.tooLong == 0)
        // Only what the scripts back is kept, as the scripts say it (the script is named by its path, the scene by its heading).
        #expect(result.items[0].sources == [SourceRef(script: "Main/shop.fountain", scene: "INT. RADIO REPAIR SHOP - NIGHT", quote: "Nine years, Mara.")])
        #expect(result.items[1].sources.count == 1 && result.items[1].sources[0].quote == "cracked 1970s set")
        // The canon went with the request, with its sources, in the fact's own words.
        let user = try #require(fake.requests[0].request.messages.last?.content)
        #expect(user.contains("<canon>\n[fact-1] JONAS · background: Jonas has known Mara for nine years.\n  source: script=\"Main/shop.fountain\""))
        #expect(fake.requests[0].request.systemPrompt == sparringSystemPrompt(.contradictions))
    }

    @Test func aReplyThatIsNotJsonIsRepairedOnceThenItIsAnErrorNeverProse() async throws {
        let repaired = Replies(["Sure! Here are some questions: who is Jonas?", Self.items(["Who is Jonas?"])])
        let ok = try await Sparring.run(Self.input(.questions), completer: repaired)
        #expect(ok.items.map(\.text) == ["Who is Jonas?"] && repaired.count == 2)
        let second = try #require(repaired.requests[1].request.messages.map(\.content))
        #expect(second.last == sparringRepairInstruction(.questions) && second.contains("Sure! Here are some questions: who is Jonas?"))

        let broken = Replies(["Prose.", "More prose."])
        await #expect(throws: AssistantFailure.invalidResponse) { try await Sparring.run(Self.input(.options), completer: broken) }
        #expect(broken.count == 2, "one repair, no more")
    }

    // MARK: The facts that go with a contradiction check

    @Test func theFactsAreThoseOfTheTaggedSheetsInAcceptedOrderWithTheirSources() {
        let bible = BibleFile(entries: [
            BibleEntry(id: "b-jonas", kind: .character, name: "JONAS"), BibleEntry(id: "b-mara", kind: .character, name: "MARA"),
        ])
        let source = SourceRef(script: "a.fountain", scene: "INT. A - DAY", quote: "q")
        let canon = CanonFile(facts: [
            CanonFact(id: "f1", sheet: "b-mara", field: "role", text: "Mara films.", sources: [source], acceptedAt: 1),
            CanonFact(id: "f2", sheet: "b-jonas", field: "role", text: "Jonas repairs radios.", sources: [source], acceptedAt: 2),
            CanonFact(id: "f3", sheet: "b-gone", field: "role", text: "A deleted sheet.", sources: [source], acceptedAt: 3),
            CanonFact(id: "f4", sheet: "b-jonas", field: "fact", text: "Jonas never sells.", sources: [source], acceptedAt: 4),
        ])
        let facts = sparringFacts(forSheets: ["b-jonas", "b-gone"], bible: bible, canon: canon)
        #expect(facts.map(\.id) == ["f2", "f4"] && facts[0].sheet == "JONAS" && facts[0].sources == [source])
        #expect(sparringFacts(forSheets: [], bible: bible, canon: canon).isEmpty)
    }

    // MARK: ideas.json round trip

    @Test func theSparringCacheRoundTripsAndStalenessDerivesFromTheDates() throws {
        var file = IdeasFile(cards: [IdeaCard(id: "i1", kind: .idea, text: "T", createdAt: 5, updatedAt: 100)])
        var entry = SparringEntry()
        entry.setList(SparringList(items: [SparringItem(text: "Q?")], analyzedAt: 200), for: .questions)
        entry.setList(
            SparringList(items: [SparringItem(text: "C", sources: [SourceRef(script: "a.fountain", scene: "INT. A - DAY", quote: "q")])], analyzedAt: 50),
            for: .contradictions)
        file.sparring["i1"] = entry
        let again = try IdeasFile(decoding: file.encoded())
        #expect(again == file && again.encoded() == file.encoded())
        let card = file.cards[0]
        #expect(!isSparringStale(entry.questions, card: card), "run after the last edit")
        #expect(isSparringStale(entry.contradictions, card: card), "the card changed after that run")
        #expect(!isSparringStale(entry.options, card: card), "never run is not stale")
        // An item the file holds over 300 units is dropped when it is read, not cut.
        var json = file.encoded()
        json = json.replacingOccurrences(of: "\"text\": \"Q?\"", with: "\"text\": \"" + String(repeating: "x", count: 301) + "\"")
        #expect(try IdeasFile(decoding: json).sparring["i1"]?.questions.items.isEmpty == true)
    }
}
