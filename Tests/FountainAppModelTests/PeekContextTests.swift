import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

/// Plan step 5, the pure parts: which sheet a place in the script names (`SheetMention`), the peek card (`PeekModel`),
/// the Context tab's model (`ContextModel`) and when it is rebuilt (`ContextFollower`).
@Suite struct PeekContextTests {
    // MARK: Fixtures

    static func entry(_ id: String, _ kind: BibleEntryKind, _ name: String, aliases: [String] = [], fields: [String: String] = [:], relations: [BibleRelation] = []) -> BibleEntry {
        var e = BibleEntry(id: id, kind: kind, name: name)
        e.aliases = aliases
        for (k, v) in fields { e.fields[k] = v }
        e.relations = relations
        return e
    }

    static let bible = BibleFile(entries: [
        entry("mara", .character, "MARA", aliases: ["Mara Vell"], fields: ["role": "Courier turned streamer\nSecond line"],
              relations: [BibleRelation(target: "jonas", text: "Wary allies."), BibleRelation(target: "ada", text: "Never met.")]),
        entry("jonas", .character, "Jonas", aliases: ["JOJO"], fields: ["role": "Repairs radios."],
              relations: [BibleRelation(target: "mara", text: "Dry, loyal, never says it.")]),
        entry("ada", .character, "ADA"),
        entry("eloise", .character, "Éloïse"),
        entry("shop", .location, "RADIO REPAIR SHOP", fields: ["atmosphere": "Warm bench lamp, solder smoke."]),
        entry("street", .location, "City Street"),
        entry("radio", .object, "RADIO"),
    ])

    static func mention(_ text: String, at needle: String, offset: Int = 1, in bible: BibleFile = bible) -> String? {
        let lex = LexDocument(text: text)
        let r = (text as NSString).range(of: needle)
        precondition(r.location != NSNotFound, needle)
        return SheetMention.sheet(at: r.location + offset, in: lex, bible: bible)
    }

    // MARK: SheetMention

    @Test func aCueNamesItsCharacterWithoutItsExtensions() {
        let text = "INT. SHOP - DAY\n\nMARA (V.O.)\nHello.\n\nMARA (CONT'D) ^\nAgain.\n\n@Jojo\nHi.\n"
        #expect(Self.mention(text, at: "MARA (V.O.)") == "mara")
        #expect(Self.mention(text, at: "(V.O.)", offset: 2) == "mara", "anywhere on the cue line")
        #expect(Self.mention(text, at: "MARA (CONT'D)") == "mara")
        #expect(Self.mention(text, at: "Jojo") == "jonas", "an alias, forced cue")
    }

    @Test func aWordMatchesANameOrAnAliasFoldedWholeWordsOnly() {
        let text = "INT. SHOP - DAY\n\nJojo watches Mara's hands. MARAthon. Eloise waits. Ada-like. ADA.\n"
        #expect(Self.mention(text, at: "Jojo") == "jonas", "alias, case folded")
        #expect(Self.mention(text, at: "Mara's") == "mara", "an apostrophe ends the word")
        #expect(Self.mention(text, at: "MARAthon") == nil, "a name inside another word never matches")
        #expect(Self.mention(text, at: "MARAthon", offset: 4) == nil)
        #expect(Self.mention(text, at: "Eloise") == "eloise", "diacritics folded: Éloïse")
        #expect(Self.mention(text, at: "Ada-like") == "ada", "a hyphen ends the word")
        // The click position is a boundary: the end of a word still belongs to it.
        #expect(Self.mention(text, at: "Jojo", offset: 4) == "jonas")
        #expect(Self.mention(text, at: "watches", offset: 3) == nil)
    }

    @Test func accentsFoldBothWays() {
        let b = BibleFile(entries: [Self.entry("e", .character, "Eloise")])
        #expect(Self.mention("Éloïse sings.\n", at: "Éloïse", in: b) == "e")
        // Decomposed (NFD) letters fold too.
        let nfd = "E\u{301}loi\u{308}se sings.\n"
        #expect(SheetMention.sheet(at: 2, in: LexDocument(text: nfd), bible: b) == "e")
    }

    @Test func theLongestMatchWinsAcrossSeveralWords() {
        let text = "INT. X - DAY\n\nThe radio repair shop is dark. The radio is dark. Mara Vell runs.\n"
        #expect(Self.mention(text, at: "radio repair") == "shop", "RADIO REPAIR SHOP beats RADIO")
        #expect(Self.mention(text, at: "shop is") == "shop", "from any of its words")
        #expect(Self.mention(text, at: "radio is") == "radio", "RADIO alone")
        #expect(Self.mention(text, at: "Vell") == "mara", "a two-word alias")
        #expect(Self.mention(text, at: "Mara Vell") == "mara")
    }

    @Test func aHeadingNamesItsLocationSheet() {
        let text = "INT. RADIO REPAIR SHOP - DAY\n\nAction.\n\nEXT. CITY STREET - DAWN\n\nAction.\n\n.THE VOID\n\nAction.\n"
        #expect(Self.mention(text, at: "INT.") == "shop", "anywhere on the heading")
        #expect(Self.mention(text, at: "DAY") == "shop")
        #expect(Self.mention(text, at: "CITY") == "street", "the Bible's location key, case folded")
        #expect(Self.mention(text, at: "THE VOID") == nil, "no sheet")
    }

    @Test func titlePageNotesAndBlankLinesNameNothing() {
        let text = "Title: MARA\n\nINT. SHOP - DAY\n\n[[MARA is late]]\n\n= MARA synopsis\n\nMARA runs.\n"
        #expect(Self.mention(text, at: "MARA\n") == nil, "title page")
        #expect(Self.mention(text, at: "MARA is late") == nil, "a note")
        #expect(Self.mention(text, at: "MARA synopsis") == nil, "a synopsis")
        #expect(Self.mention(text, at: "MARA runs") == "mara")
        #expect(SheetMention.sheet(at: 0, in: LexDocument(text: ""), bible: Self.bible) == nil)
        #expect(Self.mention(text, at: "MARA runs", in: BibleFile()) == nil, "no bible (a loose script)")
    }

    @Test func theNamedRangeIsTheWordsThatName() {
        let text = "INT. X - DAY\n\nThe radio repair shop is dark.\n\nMARA (V.O.)\nHi.\n"
        let lex = LexDocument(text: text)
        let ns = text as NSString
        let at = ns.range(of: "repair").location
        #expect(SheetMention.range(at: at, in: lex, bible: Self.bible) == ns.range(of: "radio repair shop"))
        #expect(SheetMention.range(at: ns.range(of: "MARA").location, in: lex, bible: Self.bible) == ns.range(of: "MARA (V.O"), "the cue's words")
        #expect(SheetMention.range(at: ns.range(of: "dark").location, in: lex, bible: Self.bible) == nil)
    }

    // MARK: Index fixtures

    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func script(_ path: String, _ text: String, age: TimeInterval?) -> ProjectIndexScript {
        ProjectIndexScript(
            path: path, name: ProjectIndex.displayName(of: path), collection: ProjectPopoverModel.collection(ofPath: path),
            analysis: ScriptAnalysis(text: text), modified: age.map { t0.addingTimeInterval(-$0) })
    }

    /// Root script (oldest), Spin-off Ep. 1 (newest), Spin-off Ep. 2 (middle).
    static let main = """
        INT. RADIO REPAIR SHOP - NIGHT

        The light counts.

        MARA
        The light. It's counting.

        MARA
        Three long, two short.

        EXT. ROOFTOP - SUNSET

        ADA
        Only at sunset.
        """
    static let ep1 = """
        EXT. CITY STREET - DAWN

        MARA
        Day nine.

        INT. RADIO REPAIR SHOP - DAY

        JONAS
        I fix radios.

        MARA
        You heard it too.

        MARA
        Again.

        INT. RADIO REPAIR SHOP - NIGHT

        MARA
        Still here.
        """
    static let ep2 = """
        INT. RADIO REPAIR SHOP - DAY

        INT. TRAIN PLATFORM - NIGHT

        JONAS
        No train.
        """

    static var index: ProjectIndex {
        ProjectIndex(scripts: [
            script("The Last Signal.fountain", main, age: 3600 * 24),
            script("Spin-off/Static — Ep. 1.fountain", ep1, age: 60),
            script("Spin-off/Static — Ep. 2.fountain", ep2, age: 3600),
        ])
    }

    // MARK: PeekModel

    @Test func thePeekCountsAppearancesPerScriptInMembershipOrderWithCollectionColours() throws {
        let card = try #require(PeekModel.card(for: "mara", bible: Self.bible, index: Self.index))
        #expect(card.name == "MARA" && card.kind == .character)
        #expect(card.subtitle == "Courier turned streamer", "the first line of the role")
        #expect(card.appearances.map(\.name) == ["The Last Signal", "Static — Ep. 1"], "membership order; Ep. 2 has no MARA")
        #expect(card.appearances.map(\.scenes) == [1, 3])
        #expect(card.appearances.map(\.lines) == [2, 4])
        #expect(card.appearances.map(\.colour) == [CollectionPalette.main, CollectionPalette.palette[0]])
    }

    @Test func threeRealLinesMostRecentScriptFirstThenSceneOrderAndTheLastSeen() throws {
        let card = try #require(PeekModel.card(for: "mara", bible: Self.bible, index: Self.index))
        #expect(card.quotes.map(\.text) == ["Day nine.", "You heard it too.", "Again."], "Ep. 1 is the most recent")
        #expect(card.quotes.map(\.scene.number) == ["1", "2", "2"])
        #expect(card.quotes.allSatisfy { $0.scene.script == "Static — Ep. 1" })
        let last = try #require(card.lastSeen)
        #expect(last.script == "Static — Ep. 1" && last.number == "3" && last.place == "radio repair shop, night")
        #expect(last.label == "Static — Ep. 1 · Sc. 3")
        // When the root script becomes the most recent, its lines come first.
        var index = Self.index
        index.scripts[0].modified = Self.t0
        let again = try #require(PeekModel.card(for: "mara", bible: Self.bible, index: index))
        #expect(again.quotes.map(\.text) == ["The light. It's counting.", "Three long, two short.", "Day nine."])
        #expect(again.lastSeen?.script == "The Last Signal" && again.lastSeen?.number == "1")
    }

    @Test func aPlacePeekQuotesFirstActionLinesOrTheHeading() throws {
        let card = try #require(PeekModel.card(for: "shop", bible: Self.bible, index: Self.index))
        #expect(card.isPlace && card.subtitle == "Warm bench lamp, solder smoke.")
        #expect(card.appearances.map(\.scenes) == [1, 2, 1])
        // Ep. 1 (newest): two scenes there, no action line -> their headings; then Ep. 2 (empty scene: its heading).
        #expect(card.quotes.map(\.text) == ["INT. RADIO REPAIR SHOP - DAY", "INT. RADIO REPAIR SHOP - NIGHT", "INT. RADIO REPAIR SHOP - DAY"])
        #expect(card.quotes.map(\.scene.script) == ["Static — Ep. 1", "Static — Ep. 1", "Static — Ep. 2"])
        let older = try #require(PeekModel.card(for: "shop", bible: Self.bible, index: ProjectIndex(scripts: [Self.index.scripts[0]])))
        #expect(older.quotes.map(\.text) == ["The light counts."], "the first action line")
        #expect(PeekModel.card(for: "nobody", bible: Self.bible, index: Self.index) == nil)
    }

    // MARK: ContextModel

    static func scene(_ number: String, in path: String, of index: ProjectIndex = index) -> OutlineScene {
        index.script(at: path)!.analysis.scenes.first { $0.number == number }!
    }

    @Test func peopleComeInTheOrderOfTheirFirstCueWithRoleRelationsLastAppearanceAndOneLine() throws {
        let ep1 = "Spin-off/Static — Ep. 1.fountain"
        let model = ContextModel.build(scene: Self.scene("2", in: ep1), scriptPath: ep1, index: Self.index, bible: Self.bible)
        #expect(model.people.map(\.name) == ["Jonas", "MARA"], "JONAS speaks first")
        let jonas = model.people[0], mara = model.people[1]
        #expect(jonas.role == "Repairs radios." && mara.role == "Courier turned streamer")
        // Both directions, each relation once (on the sheet that holds it); ADA is not here, so MARA -> ADA is not shown.
        #expect(jonas.relations == [.init(other: "MARA", text: "Dry, loyal, never says it.")])
        #expect(mara.relations == [.init(other: "Jonas", text: "Wary allies.")])
        // Last appearance in ANOTHER script: MARA is in the root script; JONAS in Ep. 2.
        #expect(mara.lastElsewhere?.script == "The Last Signal" && mara.lastElsewhere?.number == "1")
        #expect(jonas.lastElsewhere?.script == "Static — Ep. 2" && jonas.lastElsewhere?.number == "2")
        // One real line, from the last appearance shown above it (never from this scene).
        #expect(mara.line != nil && mara.line?.scene == mara.lastElsewhere)
        #expect(jonas.line != nil && jonas.line?.scene == jonas.lastElsewhere)
        // The place: atmosphere and the other scripts where it appears.
        let place = try #require(model.place)
        #expect(place.name == "RADIO REPAIR SHOP" && place.atmosphere == "Warm bench lamp, solder smoke.")
        #expect(place.elsewhere.map(\.name) == ["The Last Signal", "Static — Ep. 2"])
        #expect(place.elsewhere.map(\.numbers) == [["1"], ["1"]])
        #expect(model.canon.isEmpty && model.ideas.isEmpty, "nothing in canon.json / ideas.json: no section")
    }

    @Test func aCharacterWithoutASheetIsStillPresentWithoutRoleOrRelations() {
        let b = BibleFile(entries: [Self.entry("mara", .character, "MARA")])
        let path = "The Last Signal.fountain"
        let model = ContextModel.build(scene: Self.scene("2", in: path), scriptPath: path, index: Self.index, bible: b)
        #expect(model.people.map(\.name) == ["ADA"])
        #expect(model.people[0].sheetID == nil && model.people[0].role.isEmpty && model.people[0].relations.isEmpty)
        #expect(model.people[0].lastElsewhere == nil && model.people[0].line == nil, "ADA is nowhere else")
        #expect(model.place == nil, "no sheet for the rooftop")
    }

    @Test func canonAndIdeasOfThePresentSheetsWithTheirSources() {
        let ep1 = "Spin-off/Static — Ep. 1.fountain"
        let canon = CanonFile(facts: [
            CanonFact(id: "f1", sheet: "mara", field: "fact", text: "Mara and Jonas meet at the crossing.",
                      sources: [SourceRef(script: "The Last Signal.fountain", scene: "int. radio repair shop - night", quote: "x"),
                                SourceRef(script: "Gone.fountain", scene: "INT. NOWHERE - DAY", quote: "y")]),
            CanonFact(id: "f2", sheet: "ada", field: "fact", text: "Ada is not here."),
            CanonFact(id: "f3", sheet: "shop", field: "fact", text: "Opened in 1974."),
        ])
        let ideas = IdeasFile(cards: [
            IdeaCard(id: "i1", kind: .whatIf, text: "What if the pattern changes?", sheets: ["mara"]),
            IdeaCard(id: "i2", kind: .idea, text: "About Ada only.", sheets: ["ada"]),
            IdeaCard(id: "i3", kind: .question, text: "Who opened the shop?", sheets: ["ada", "shop", "jonas"]),
        ])
        let model = ContextModel.build(scene: Self.scene("2", in: ep1), scriptPath: ep1, index: Self.index, bible: Self.bible, canon: canon, ideas: ideas)
        #expect(model.canon.map(\.id) == ["f1", "f3"])
        #expect(model.canon[0].sources[0].scene?.label == "The Last Signal · Sc. 1", "heading folded")
        #expect(model.canon[0].sources[1].scene == nil && model.canon[0].sources[1].script == "Gone", "source not found")
        #expect(model.ideas.map(\.id) == ["i1", "i3"])
        #expect(model.ideas[1].names == ["RADIO REPAIR SHOP", "Jonas"], "the present sheets only, in the card's order")
    }

    // MARK: Following the caret

    @MainActor @Test func theContextIsRebuiltOnASceneChangeNotOnACaretMoveInsideTheScene() async {
        let session = SessionModel()
        let lex = LexDocument(text: Self.ep1)
        await session.analyzeNow(lex)
        session.projectName = "The Last Signal"
        session.projectScriptPath = "Spin-off/Static — Ep. 1.fountain"
        session.projectIndex = Self.index
        session.bible = Self.bible
        let follower = ContextFollower()
        let scenes = session.analysis.scenes
        session.caretMoved(to: scenes[1].offset)
        follower.update(from: session)
        #expect(follower.builds == 1 && follower.model?.scene.number == "2")
        for step in 1..<20 {
            session.caretMoved(to: scenes[1].offset + step)
            follower.update(from: session)
        }
        #expect(follower.builds == 1, "a caret move inside the scene rebuilds nothing")
        session.caretMoved(to: scenes[2].offset + 3)
        follower.update(from: session)
        #expect(follower.builds == 2 && follower.model?.scene.number == "3")
        // A project change (a sheet edited in any window) rebuilds once.
        session.bible = BibleFile(entries: Self.bible.entries.filter { $0.id != "jonas" })
        follower.update(from: session)
        follower.update(from: session)
        #expect(follower.builds == 3)
        // A loose script: no model.
        session.projectName = nil
        follower.update(from: session)
        #expect(follower.model == nil)
    }
}
