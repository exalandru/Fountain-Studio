import Foundation
import Testing

import FountainCore

// Projects, plan Step 1: `world.json`, `canon.json`, `ideas.json`. Limits are literals on purpose.

private func src(_ script: String = "a.fountain") -> String { "{\"script\":\(q(script)),\"scene\":\"S\",\"quote\":\"Q\"}" }

// MARK: world.json

@Suite struct WorldFileTests {
    private func decode(_ text: String) throws -> WorldFile { try WorldFile(decoding: text) }
    private func world(_ body: String) -> String { "{\"format\":1,\(body)}" }
    private func event(_ body: String) throws -> WorldEvent {
        try decode(world("\"events\":[{\"id\":\"e1\",\(body)}]")).events[0]
    }

    @Test func defaultBytes() throws {
        let expected = "{\n  \"events\": [],\n  \"format\": 1,\n  \"rules\": []\n}\n"
        #expect(WorldFile().encoded() == expected)
        #expect(try decode("{\"format\":1}") == WorldFile())
        #expect(try decode("{\"format\":1,\"rules\":{},\"events\":\"x\"}") == WorldFile())
    }

    @Test func roundTripsAndKeepsTheAuthorsOrder() throws {
        let original = WorldFile(
            rules: [WorldRule(id: "r-z", text: "Z first.\nSecond line."), WorldRule(id: "r-a", text: "A second.")],
            events: [
                WorldEvent(
                    id: "ev-2", label: "1987", title: "The launch", text: "T", sheets: ["bib-1", "bib-2"],
                    sources: [SourceRef(script: "Main story/Pilot.fountain", scene: "INT. LAB", quote: "Go.")]),
                WorldEvent(id: "ev-1", label: "Year 3"),
            ])
        let text = original.encoded()
        let back = try decode(text)
        #expect(back == original)
        #expect(back.rules.map(\.id) == ["r-z", "r-a"] && back.events.map(\.id) == ["ev-2", "ev-1"])
        #expect(back.encoded() == text)
        #expect(try JSONDecoder().decode(WorldFile.self, from: try JSONEncoder().encode(original)) == original)
    }

    @Test func ruleTextAndListAreBounded() throws {
        func text(_ n: Int) throws -> Int {
            try units(decode(world("\"rules\":[{\"id\":\"r\",\"text\":\"\(R("t", n))\"}]")).rules[0].text)
        }
        #expect(try text(1_000) == 1_000 && text(1_001) == 1_000)
        func count(_ n: Int) throws -> Int {
            try decode(world("\"rules\":\(jarr((0..<n).map { "{\"id\":\"r\($0)\",\"text\":\"x\"}" }))")).rules.count
        }
        #expect(try count(200) == 200 && count(201) == 200)
    }

    @Test func eventFieldsAreBounded() throws {
        let ok = try event("\"label\":\"\(R("l", 60))\",\"title\":\"\(R("t", 200))\",\"text\":\"\(R("x", 4_000))\"")
        #expect(units(ok.label) == 60 && units(ok.title) == 200 && units(ok.text) == 4_000)
        let over = try event("\"label\":\"\(R("l", 61))\",\"title\":\"\(R("t", 201))\",\"text\":\"\(R("x", 4_001))\"")
        #expect(units(over.label) == 60 && units(over.title) == 200 && units(over.text) == 4_000)
        let wrong = try event("\"label\":1,\"title\":null,\"text\":[],\"sheets\":\"x\",\"sources\":{}")
        #expect(wrong == WorldEvent(id: "e1"))
    }

    @Test func eventListsAreBounded() throws {
        func events(_ n: Int) throws -> Int {
            try decode(world("\"events\":\(jarr((0..<n).map { "{\"id\":\"e\($0)\"}" }))")).events.count
        }
        #expect(try events(500) == 500 && events(501) == 500)
        func sheets(_ n: Int) throws -> Int {
            try event("\"sheets\":\(jarr((0..<n).map { q("bib-\($0)") }))").sheets.count
        }
        #expect(try sheets(50) == 50 && sheets(51) == 50)
        func sources(_ n: Int) throws -> Int {
            try event("\"sources\":\(jarr((0..<n).map { _ in src() }))").sources.count
        }
        #expect(try sources(20) == 20 && sources(21) == 20)
    }

    @Test func sheetIdsAreValidatedAndUnique() throws {
        let e = try event("\"sheets\":[\"bib-1\",\"bib-1\",\"bad id\",\"\",7,null,\"é\",\"bib-2\",\"\(R("a", 81))\"]")
        #expect(e.sheets == ["bib-1", "bib-2"])
    }

    @Test func idsFollowTheBiblesRule() throws {
        let w = try decode(
            world(
                "\"rules\":[{\"id\":\"r1\",\"text\":\"first\"},{\"id\":\"r1\",\"text\":\"second\"},{\"id\":\"\"},{\"text\":\"no id\"},{\"id\":3},\"x\",null,{\"id\":\"bad id\"},{\"id\":\"r2\"}]"
            ))
        #expect(w.rules.map(\.id) == ["r1", "r2"])
        #expect(w.rules[0].text == "first")
        // Rules and events are two lists: the same id may appear in both.
        let both = try decode(world("\"rules\":[{\"id\":\"x\"}],\"events\":[{\"id\":\"x\"}]"))
        #expect(both.rules.count == 1 && both.events.count == 1)
    }

    @Test func unknownFieldsAreKeptAtTheRootAndInRulesAndEventsOnly() throws {
        let text = world(
            "\"glossary\":[{\"term\":\"x\"}],\"rules\":[{\"id\":\"r\",\"text\":\"t\",\"weight\":3}],\"events\":[{\"id\":\"e\",\"era\":{\"a\":[1]},\"sources\":[{\"script\":\"a.fountain\",\"scene\":\"S\",\"quote\":\"Q\",\"x\":1}]}]"
        )
        let first = try decode(text)
        #expect(try decode(first.encoded()) == first)
        let out = try jparse(first.encoded()).objectValue
        #expect(out?["glossary"] != nil, "the root keeps what it does not know; there is no glossary field of its own")
        #expect(out?["rules"]?.arrayValue?[0].objectValue?["weight"] == .number(3))
        let ev = out?["events"]?.arrayValue?[0].objectValue
        #expect(ev?["era"] == (try jparse("{\"a\":[1]}")))
        #expect(ev?["sources"]?.arrayValue?[0].objectValue?["x"] == nil)
    }

    @Test func bytesAreDeterministic() throws {
        let a = try decode("{\"format\":1,\"events\":[{\"title\":\"T\",\"id\":\"e\"}],\"rules\":[{\"text\":\"t\",\"id\":\"r\"}],\"zz\":1}")
        let b = try decode("{\"zz\":1,\"rules\":[{\"id\":\"r\",\"text\":\"t\"}],\"events\":[{\"id\":\"e\",\"title\":\"T\"}],\"format\":1}")
        #expect(a.encoded() == b.encoded() && a == b)
    }
}

// MARK: canon.json

@Suite struct CanonFileTests {
    private func decode(_ text: String) throws -> CanonFile { try CanonFile(decoding: text) }
    private func canon(_ body: String) -> String { "{\"format\":1,\(body)}" }
    private func fact(_ id: String = "f1", sheet: String = "bib-1", field: String = "role", text: String = "t", rest: String = "") -> String {
        "{\"id\":\(q(id)),\"sheet\":\(q(sheet)),\"field\":\(q(field)),\"text\":\(q(text)),\"acceptedAt\":5\(rest.isEmpty ? "" : ",")\(rest)}"
    }
    private func proposal(_ id: String = "p1", name: String = "ALICE", field: String = "role", text: String = "t", rest: String = "") -> String {
        "{\"id\":\(q(id)),\"sheetName\":\(q(name)),\"field\":\(q(field)),\"text\":\(q(text))\(rest.isEmpty ? "" : ",")\(rest)}"
    }

    @Test func defaultBytes() throws {
        let expected = """
            {
              "facts": [],
              "format": 1,
              "proposals": {
                "analyzedAt": null,
                "items": [],
                "rejected": []
              }
            }

            """
        #expect(CanonFile().encoded() == expected)
        #expect(try decode("{\"format\":1}") == CanonFile())
        #expect(try decode("{\"format\":1,\"facts\":7,\"proposals\":[]}") == CanonFile())
    }

    @Test func fieldsAreTheUnionOfTheSheetKindsPlusFact() {
        #expect(canonFieldKeys == ["role", "wants", "fears", "arc", "voice", "background", "atmosphere", "meaning", "history", "significance", "definition", "rules", "fact"])
        for key in canonFieldKeys { #expect(isCanonField(key)) }
        for bad in ["", "Role", "facts", "name", "aliases", "role ", "fact\u{0}"] { #expect(!isCanonField(bad), "\(bad)") }
        #expect(!isCanonField(nil))
        // Every field of every kind is accepted: the kind of the sheet is not known in this file.
        for kind in BibleEntryKind.allCases { for key in kind.fields { #expect(isCanonField(key)) } }
    }

    @Test func roundTrips() throws {
        let original = CanonFile(
            facts: [
                CanonFact(
                    id: "f-1", sheet: "bib-1", field: "fact", text: "Alice is left-handed.\nSecond line.",
                    sources: [SourceRef(script: "a.fountain", scene: "INT. HALL", quote: "Left hand.")], acceptedAt: 1_770_000_000_000),
                CanonFact(id: "f-2", sheet: "bib-2", field: "atmosphere", text: "Cold.", acceptedAt: 7),
            ],
            proposals: CanonProposals(
                items: [
                    CanonProposal(
                        id: "p-1", sheetName: "ALICE", field: "wants", text: "Out.",
                        sources: [SourceRef(script: "b.fountain", scene: "S", quote: "Q")], conflictsWith: "f-1"),
                    CanonProposal(id: "p-2", sheetName: "Bob", field: "fact", text: "x"),
                ], analyzedAt: 12.5, rejected: ["k1", "k2"]))
        let text = original.encoded()
        let back = try decode(text)
        #expect(back == original && back.encoded() == text)
        #expect(try JSONDecoder().decode(CanonFile.self, from: try JSONEncoder().encode(original)) == original)
    }

    @Test func factsAreValidated() throws {
        let f = try decode(
            canon(
                "\"facts\":[\(fact("f1")),\(fact("f1", text: "dup")),\(fact("f2", field: "nonsense")),\(fact("f3", field: "Role")),\(fact("f4", sheet: "bad id")),\(fact("f5", text: "")),{\"id\":\"f6\",\"sheet\":\"bib-1\",\"field\":\"role\"},{\"id\":\"f7\",\"sheet\":\"bib-1\",\"field\":\"role\",\"text\":4},\(fact("")),\(fact("f8", field: "fact")),\"x\",null,7]"
            )).facts
        #expect(f.map(\.id) == ["f1", "f8"])
        #expect(f[0].text == "t", "a repeated id keeps the first")
    }

    @Test func aFactMissingTheSheetOrFieldIsDropped() throws {
        let f = try decode(canon("\"facts\":[{\"id\":\"a\",\"field\":\"role\",\"text\":\"t\"},{\"id\":\"b\",\"sheet\":\"s\",\"text\":\"t\"},{\"id\":\"c\",\"sheet\":7,\"field\":\"role\",\"text\":\"t\"}]")).facts
        #expect(f.isEmpty)
    }

    @Test func acceptedAtIsAFiniteNumberElseZero() throws {
        func at(_ raw: String) throws -> Double {
            try decode(canon("\"facts\":[{\"id\":\"f\",\"sheet\":\"s\",\"field\":\"role\",\"text\":\"t\",\"acceptedAt\":\(raw)}]")).facts[0].acceptedAt
        }
        #expect(try at("12.5") == 12.5 && at("1e999") == 0 && at("\"5\"") == 0 && at("null") == 0 && at("[]") == 0)
        #expect(try decode(canon("\"facts\":[{\"id\":\"f\",\"sheet\":\"s\",\"field\":\"role\",\"text\":\"t\"}]")).facts[0].acceptedAt == 0)
    }

    @Test func factLimits() throws {
        func text(_ n: Int) throws -> Int { try units(decode(canon("\"facts\":[\(fact(text: R("t", n)))]")).facts[0].text) }
        #expect(try text(4_000) == 4_000 && text(4_001) == 4_000)
        func count(_ n: Int) throws -> Int {
            try decode(canon("\"facts\":\(jarr((0..<n).map { fact("f\($0)") }))")).facts.count
        }
        #expect(try count(5_000) == 5_000 && count(5_001) == 5_000)
        func sources(_ n: Int) throws -> Int {
            try decode(canon("\"facts\":[\(fact(rest: "\"sources\":\(jarr((0..<n).map { _ in src() }))"))]")).facts[0].sources.count
        }
        #expect(try sources(20) == 20 && sources(21) == 20)
    }

    @Test func factsKeepUnknownFieldsAndSourcesDoNot() throws {
        let text = canon("\"x\":1,\"facts\":[\(fact(rest: "\"confidence\":{\"a\":[1]},\"sources\":[{\"script\":\"a.fountain\",\"scene\":\"S\",\"quote\":\"Q\",\"y\":2}]"))]")
        let first = try decode(text)
        #expect(try decode(first.encoded()) == first)
        let out = try jparse(first.encoded()).objectValue
        #expect(out?["x"] == .number(1))
        let f = out?["facts"]?.arrayValue?[0].objectValue
        #expect(f?["confidence"] == (try jparse("{\"a\":[1]}")))
        #expect(f?["sources"]?.arrayValue?[0].objectValue?["y"] == nil)
    }

    @Test func proposalsAreValidated() throws {
        let p = try decode(
            canon(
                "\"proposals\":{\"items\":[\(proposal("p1")),\(proposal("p1", text: "dup")),\(proposal("p2", field: "bogus")),\(proposal("p3", name: "   ")),\(proposal("p4", text: "")),\(proposal("bad id")),{\"id\":\"p5\",\"field\":\"role\",\"text\":\"t\"},{\"id\":\"p6\",\"sheetName\":\"A\",\"field\":\"role\"},\"x\",null,\(proposal("p7", name: "  spaced   name ")),\(proposal("p8", rest: "\"conflictsWith\":\"f1\"")),\(proposal("p9", rest: "\"conflictsWith\":\"bad id\"")),\(proposal("p10", rest: "\"conflictsWith\":7")),\(proposal("p11", rest: "\"conflictsWith\":null"))]}"
            )).proposals
        #expect(p.items.map(\.id) == ["p1", "p7", "p8", "p9", "p10", "p11"])
        #expect(p.items[1].sheetName == "spaced name")
        #expect(p.items.map(\.conflictsWith) == [nil, nil, "f1", nil, nil, nil])
        #expect(p.items[0].text == "t", "a repeated id keeps the first")
    }

    @Test func proposalLimits() throws {
        func proposals(_ body: String) throws -> CanonProposals { try decode(canon("\"proposals\":{\(body)}")).proposals }
        func count(_ n: Int) throws -> Int {
            try proposals("\"items\":\(jarr((0..<n).map { proposal("p\($0)") }))").items.count
        }
        #expect(try count(500) == 500 && count(501) == 500)
        func name(_ n: Int) throws -> Int { try units(proposals("\"items\":[\(proposal(name: R("n", n)))]").items[0].sheetName) }
        #expect(try name(120) == 120 && name(121) == 120)
        func text(_ n: Int) throws -> Int { try units(proposals("\"items\":[\(proposal(text: R("t", n)))]").items[0].text) }
        #expect(try text(4_000) == 4_000 && text(4_001) == 4_000)
        func sources(_ n: Int) throws -> Int {
            try proposals("\"items\":[\(proposal(rest: "\"sources\":\(jarr((0..<n).map { _ in src() }))"))]").items[0].sources.count
        }
        #expect(try sources(20) == 20 && sources(21) == 20)
        func rejected(_ n: Int) throws -> Int {
            try proposals("\"rejected\":\(jarr((0..<n).map { q("k\($0)") }))").rejected.count
        }
        #expect(try rejected(5_000) == 5_000 && rejected(5_001) == 5_000)
        func key(_ n: Int) throws -> Int { try units(proposals("\"rejected\":[\"\(R("k", n))\"]").rejected[0]) }
        #expect(try key(200) == 200 && key(201) == 200)
    }

    @Test func rejectedKeepsStringsOnly() throws {
        let p = try decode(canon("\"proposals\":{\"rejected\":[\"a\",7,null,\"\",[],{},\"b\",\"a\"]}")).proposals
        #expect(p.rejected == ["a", "b", "a"])
    }

    @Test func analyzedAtIsFiniteOrNil() throws {
        func at(_ raw: String) throws -> Double? { try decode(canon("\"proposals\":{\"analyzedAt\":\(raw)}")).proposals.analyzedAt }
        #expect(try at("3.5") == 3.5 && at("1e999") == nil && at("\"x\"") == nil && at("null") == nil)
    }

    @Test func theProposalCacheKeepsNothingBeyondItsSchema() throws {
        let text = canon("\"proposals\":{\"items\":[\(proposal(rest: "\"mood\":1,\"sources\":[]"))],\"model\":\"x\",\"analyzedAt\":1}")
        let out = try jparse(try decode(text).encoded()).objectValue?["proposals"]?.objectValue
        #expect(out?["model"] == nil)
        #expect(out?["items"]?.arrayValue?[0].objectValue?["mood"] == nil)
        #expect(Set(out?.keys ?? []) == ["items", "analyzedAt", "rejected"])
    }

    @Test func bytesAreDeterministic() throws {
        let a = try decode("{\"format\":1,\"facts\":[\(fact())],\"z\":1,\"proposals\":{\"rejected\":[\"k\"],\"items\":[]}}")
        let b = try decode("{\"proposals\":{\"items\":[],\"rejected\":[\"k\"]},\"z\":1,\"facts\":[\(fact())],\"format\":1}")
        #expect(a.encoded() == b.encoded() && a == b)
    }
}

// MARK: ideas.json

@Suite struct IdeasFileTests {
    private func decode(_ text: String) throws -> IdeasFile { try IdeasFile(decoding: text) }
    private func ideas(_ body: String) -> String { "{\"format\":1,\(body)}" }
    private func card(_ id: String = "c1", kind: String = "idea", rest: String = "") -> String {
        "{\"id\":\(q(id)),\"kind\":\(q(kind))\(rest.isEmpty ? "" : ",")\(rest)}"
    }
    private func item(_ text: String, rest: String = "") -> String { "{\"text\":\(q(text))\(rest.isEmpty ? "" : ",")\(rest)}" }

    @Test func defaultBytes() throws {
        #expect(IdeasFile().encoded() == "{\n  \"cards\": [],\n  \"format\": 1,\n  \"sparring\": {}\n}\n")
        #expect(try decode("{\"format\":1}") == IdeasFile())
        #expect(try decode("{\"format\":1,\"cards\":{},\"sparring\":[]}") == IdeasFile())
    }

    @Test func roundTrips() throws {
        var sparring = OrderedMap<SparringEntry>()
        sparring["c-1"] = SparringEntry(
            questions: SparringList(items: [SparringItem(text: "Why now?")], analyzedAt: 5),
            contradictions: SparringList(
                items: [SparringItem(text: "Alice is dead in ep. 1.", sources: [SourceRef(script: "a.fountain", scene: "S", quote: "Q")])],
                analyzedAt: 6),
            options: SparringList(items: [SparringItem(text: "Cut the call."), SparringItem(text: "Delay it.")]))
        let original = IdeasFile(
            cards: [
                IdeaCard(id: "c-1", kind: .idea, text: "A signal.\nTwo lines.", sheets: ["bib-1"], collection: "Spin-off", order: 2, createdAt: 10, updatedAt: 20),
                IdeaCard(id: "c-2", kind: .whatIf, order: -3),
                IdeaCard(id: "c-3", kind: .question),
            ], sparring: sparring)
        let text = original.encoded()
        let back = try decode(text)
        #expect(back == original && back.encoded() == text)
        #expect(try JSONDecoder().decode(IdeasFile.self, from: try JSONEncoder().encode(original)) == original)
    }

    @Test func kindIsAClosedSet() throws {
        #expect(IdeaKind.allCases.map(\.rawValue) == ["idea", "whatIf", "question"])
        let c = try decode(ideas("\"cards\":[\(card("a", kind: "idea")),\(card("b", kind: "whatIf")),\(card("c", kind: "question")),\(card("d", kind: "what-if")),\(card("e", kind: "Idea")),\(card("f", kind: "")),{\"id\":\"g\"},{\"id\":\"h\",\"kind\":3}]")).cards
        #expect(c.map(\.id) == ["a", "b", "c"])
        #expect(c.map(\.kind) == [.idea, .whatIf, .question])
    }

    @Test func cardsDefaultAndSanitise() throws {
        let c = try decode(ideas("\"cards\":[\(card(rest: "\"text\":4,\"sheets\":\"x\",\"collection\":7,\"order\":\"3\",\"createdAt\":\"x\",\"updatedAt\":1e999"))]")).cards[0]
        #expect(c == IdeaCard(id: "c1", kind: .idea))
        let d = try decode(ideas("\"cards\":[\(card(rest: "\"order\":2.6,\"collection\":\"Main story\",\"createdAt\":3,\"updatedAt\":4.5"))]")).cards[0]
        #expect(d.order == 3 && d.collection == "Main story" && d.createdAt == 3 && d.updatedAt == 4.5)
        #expect(try decode(ideas("\"cards\":[\(card(rest: "\"order\":1e30"))]")).cards[0].order == 1_000_000_000)
        #expect(try decode(ideas("\"cards\":[\(card(rest: "\"order\":-1e30"))]")).cards[0].order == -1_000_000_000)
    }

    @Test func collectionFollowsTheFolderNameRule() throws {
        func collection(_ raw: String) throws -> String? {
            try decode(ideas("\"cards\":[\(card(rest: "\"collection\":\(raw)"))]")).cards[0].collection
        }
        #expect(try collection("\"Spin-off\"") == "Spin-off")
        #expect(try collection(q(R("a", 255))) == R("a", 255))
        for bad in ["null", "\"\"", "\".hidden\"", "\"a/b\"", q(R("a", 256)), "[]", "1"] { #expect(try collection(bad) == nil, "\(bad)") }
    }

    @Test func cardLimits() throws {
        func text(_ n: Int) throws -> Int { try units(decode(ideas("\"cards\":[\(card(rest: "\"text\":\"\(R("t", n))\""))]")).cards[0].text) }
        #expect(try text(4_000) == 4_000 && text(4_001) == 4_000)
        func count(_ n: Int) throws -> Int { try decode(ideas("\"cards\":\(jarr((0..<n).map { card("c\($0)") }))")).cards.count }
        #expect(try count(2_000) == 2_000 && count(2_001) == 2_000)
        func sheets(_ n: Int) throws -> Int {
            try decode(ideas("\"cards\":[\(card(rest: "\"sheets\":\(jarr((0..<n).map { q("bib-\($0)") }))"))]")).cards[0].sheets.count
        }
        #expect(try sheets(50) == 50 && sheets(51) == 50)
        #expect(try decode(ideas("\"cards\":[\(card(rest: "\"sheets\":[\"a\",\"a\",\"bad id\",1,\"b\"]"))]")).cards[0].sheets == ["a", "b"])
    }

    @Test func idsFollowTheBiblesRule() throws {
        let c = try decode(ideas("\"cards\":[\(card("x", rest: "\"text\":\"first\"")),\(card("x", rest: "\"text\":\"second\"")),\(card("bad id")),\(card("")),\"x\",null,\(card("y"))]")).cards
        #expect(c.map(\.id) == ["x", "y"] && c[0].text == "first")
        // An invalid card still claims its id.
        let claimed = try decode(ideas("\"cards\":[\(card("z", kind: "bogus")),\(card("z"))]")).cards
        #expect(claimed.isEmpty)
    }

    @Test func unknownFieldsAreKeptAtTheRootAndInCardsOnly() throws {
        let text = ideas(
            "\"board\":{\"cols\":[1]},\"cards\":[\(card(rest: "\"colour\":\"red\",\"column\":2"))],\"sparring\":{\"c1\":{\"questions\":{\"items\":[],\"model\":\"m\"},\"extra\":1,\"tone\":\"x\"}}"
        )
        let first = try decode(text)
        #expect(try decode(first.encoded()) == first)
        let out = try jparse(first.encoded()).objectValue
        #expect(out?["board"] == (try jparse("{\"cols\":[1]}")))
        let c = out?["cards"]?.arrayValue?[0].objectValue
        #expect(c?["colour"] == .string("red") && c?["column"] == .number(2))
        let s = out?["sparring"]?.objectValue?["c1"]?.objectValue
        #expect(s?["extra"] == nil && s?["tone"] == nil)
        #expect(s?["questions"]?.objectValue?["model"] == nil)
    }

    @Test func sparringIsKeyedByCardIdAndBounded() throws {
        func entries(_ n: Int) throws -> Int {
            let body = (0..<n).map { "\(q("c\($0)")):{}" }.joined(separator: ",")
            return try decode(ideas("\"sparring\":{\(body)}")).sparring.count
        }
        #expect(try entries(2_000) == 2_000 && entries(2_001) == 2_000)
        let s = try decode(ideas("\"sparring\":{\"ok\":{},\"bad id\":{},\"\":{},\"str\":\"x\",\"n\":null,\"arr\":7,\"é\":{}}")).sparring
        #expect(s.keys == ["ok"])
        #expect(s["ok"] == SparringEntry())
    }

    /// "One line, no prose": a sparring item longer than 300 UTF-16 units is dropped, not cut.
    @Test func anItemOverThreeHundredUnitsIsDroppedNotCut() throws {
        func items(_ list: String...) throws -> [SparringItem] {
            try decode(ideas("\"sparring\":{\"c\":{\"questions\":{\"items\":\(jarr(list))}}}")).sparring["c"]!.questions.items
        }
        let at300 = try items(item(R("a", 300)))
        #expect(at300.count == 1 && units(at300[0].text) == 300)
        #expect(try items(item(R("a", 301))).isEmpty, "301 units: dropped, not cut to 300")
        #expect(try items(item(R("a", 5_000))).isEmpty)
        let mixed = try items(item("short"), item(R("a", 301)), item("also short"))
        #expect(mixed.map(\.text) == ["short", "also short"])
        // Units, not characters: 150 astral characters are 300 units, 151 are 302.
        #expect(try items(item(R("😀", 150))).count == 1)
        #expect(try items(item(R("😀", 151))).isEmpty)
        // The same cap for the three lists.
        let all = try decode(ideas("\"sparring\":{\"c\":{\"questions\":{\"items\":[\(item(R("a", 301)))]},\"contradictions\":{\"items\":[\(item(R("a", 301)))]},\"options\":{\"items\":[\(item(R("a", 301)))]}}}")).sparring["c"]!
        #expect(all == SparringEntry())
    }

    @Test func sparringItemsAreValidatedAndBounded() throws {
        func list(_ body: String) throws -> SparringList {
            try decode(ideas("\"sparring\":{\"c\":{\"options\":{\(body)}}}")).sparring["c"]!.options
        }
        let l = try list("\"items\":[\(item("ok")),\(item("")),{\"text\":4},{},\"x\",null,\(item("with sources", rest: "\"sources\":[\(src()),{\"script\":\"../x.fountain\",\"scene\":\"S\",\"quote\":\"Q\"}]"))],\"analyzedAt\":9")
        #expect(l.items.map(\.text) == ["ok", "with sources"])
        #expect(l.items[1].sources == [SourceRef(script: "a.fountain", scene: "S", quote: "Q")])
        #expect(l.analyzedAt == 9)
        func count(_ n: Int) throws -> Int { try list("\"items\":\(jarr((0..<n).map { item("i\($0)") }))").items.count }
        #expect(try count(50) == 50 && count(51) == 50)
        func sources(_ n: Int) throws -> Int {
            try list("\"items\":[\(item("x", rest: "\"sources\":\(jarr((0..<n).map { _ in src() }))"))]").items[0].sources.count
        }
        #expect(try sources(20) == 20 && sources(21) == 20)
        #expect(try list("\"analyzedAt\":1e999").analyzedAt == nil)
        #expect(try list("\"analyzedAt\":\"x\"").analyzedAt == nil)
    }

    @Test func bytesAreDeterministic() throws {
        let a = try decode("{\"format\":1,\"cards\":[\(card(rest: "\"text\":\"t\""))],\"sparring\":{\"b\":{},\"a\":{}},\"z\":1}")
        let b = try decode("{\"z\":1,\"sparring\":{\"a\":{},\"b\":{}},\"cards\":[{\"text\":\"t\",\"kind\":\"idea\",\"id\":\"c1\"}],\"format\":1}")
        #expect(a.encoded() == b.encoded() && a == b)
    }
}
