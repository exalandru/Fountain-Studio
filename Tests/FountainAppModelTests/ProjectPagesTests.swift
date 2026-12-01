import FountainCore
import Foundation
import Testing

@testable import FountainAppModel

// Plan step 6, pure parts: the Brief and World pages' models and edits, the relations edits, the names a request
// is relevant to, and the "What the assistant sees" model.

private func entry(_ id: String, _ kind: BibleEntryKind, _ name: String, aliases: [String] = [], fields: [(String, String)] = []) -> BibleEntry {
    var map = OrderedMap<String>()
    for (k, v) in fields { map[k] = v }
    return BibleEntry(id: id, kind: kind, name: name, aliases: aliases, fields: map)
}

private func script(_ path: String, collection: String?) -> ProjectIndexScript {
    ProjectIndexScript(path: path, name: ProjectIndex.displayName(of: path), collection: collection, analysis: ScriptAnalysis(text: "INT. CAFE - DAY\n\nJULIE\nHi.\n"))
}

@Suite struct BriefPageTests {
    @Test func oneBlockPerCollectionOfTheMembershipWithItsNote() {
        var manifest = ManifestFile()
        manifest.collections["Spin-off"] = CollectionNote(note: "Handheld.", format: "YouTube")
        manifest.collections["Gone"] = CollectionNote(note: "Not a collection of the membership.", format: "")
        let index = ProjectIndex(scripts: [
            script("Root.fountain", collection: nil), script("Main story/A.fountain", collection: "Main story"),
            script("Main story/B.fountain", collection: "Main story"), script("Spin-off/C.fountain", collection: "Spin-off"),
        ])
        let page = BriefPage(manifest: manifest, world: WorldFile(), index: index)
        #expect(page.collections.map(\.name) == ["Main story", "Spin-off"])
        #expect(page.collections[0].note == "" && page.collections[0].format == "")
        #expect(page.collections[1].note == "Handheld." && page.collections[1].format == "YouTube")
        #expect(page.collections[0].colour == CollectionPalette.rgb(at: 0) && page.collections[1].colour == CollectionPalette.rgb(at: 1))
        #expect(BriefPage(manifest: manifest, world: WorldFile(), index: nil).collections.isEmpty)
    }

    /// World rules have ONE home (I-P3): the Brief's model holds their count and the link, never their text.
    @Test func theBriefModelExposesOnlyTheRuleCountAndTheWorldLink() {
        let world = WorldFile(rules: [WorldRule(id: "r1", text: "SECRET RULE TEXT"), WorldRule(id: "r2", text: "Another")])
        let page = BriefPage(manifest: ManifestFile(), world: world, index: nil)
        #expect(page.worldRuleCount == 2 && page.worldLink == .world)
        let labels = Set(Mirror(reflecting: page).children.compactMap(\.label))
        #expect(labels == ["logline", "collections", "themes", "toneKeywords", "references", "moodImages", "worldRuleCount"])
        #expect(!String(describing: page).contains("SECRET RULE TEXT"))
        // And no edit of rules exists on the Brief's edits: the only door is `WorldEdits`.
        var manifest = ManifestFile()
        _ = BriefEdits.setLogline(&manifest, "x")
        #expect(!manifest.encoded().contains("rule"))
    }
}

@Suite struct BriefEditsTests {
    @Test func loglineAndCollectionNotes() {
        var m = ManifestFile()
        #expect(BriefEdits.setLogline(&m, "A courier hears a pattern.") && m.brief.logline == "A courier hears a pattern.")
        #expect(!BriefEdits.setLogline(&m, "A courier hears a pattern."), "no change, no step")
        #expect(BriefEdits.setLogline(&m, String(repeating: "x", count: 1_200)) && m.brief.logline.utf16.count == 1_000, "sanitised like a read")
        #expect(BriefEdits.setCollection(&m, folder: "Spin-off", note: "Dry humour.", format: "YouTube"))
        #expect(m.collections["Spin-off"] == CollectionNote(note: "Dry humour.", format: "YouTube"))
        #expect(BriefEdits.setCollection(&m, folder: "Spin-off", note: "Lighter."))
        #expect(m.collections["Spin-off"]?.format == "YouTube" && m.collections["Spin-off"]?.note == "Lighter.", "the other field is untouched")
        #expect(!BriefEdits.setCollection(&m, folder: "../escape", note: "x"), "a folder name that is not a collection is refused")
        #expect(m.collections.entries.count == 1)
    }

    @Test func themesAddEditRemoveReorder() {
        var m = ManifestFile()
        #expect(!BriefEdits.addTheme(&m, title: "  ", text: ""))
        #expect(BriefEdits.addTheme(&m, title: "Attention", text: "To hear is to notice."))
        #expect(BriefEdits.addTheme(&m, title: "Memory", text: ""))
        #expect(BriefEdits.addTheme(&m, title: "Counting", text: "Mara counts back."))
        #expect(m.brief.themes.map(\.title) == ["Attention", "Memory", "Counting"])
        #expect(BriefEdits.setTheme(&m, at: 1, title: "Memory vs. record", text: "The city logs."))
        #expect(m.brief.themes[1] == BriefTheme(title: "Memory vs. record", text: "The city logs."))
        #expect(!BriefEdits.setTheme(&m, at: 1, title: "Memory vs. record", text: "The city logs."))
        #expect(!BriefEdits.setTheme(&m, at: 9, title: "x", text: "y"))
        #expect(BriefEdits.moveTheme(&m, from: 2, to: 0) && m.brief.themes.map(\.title) == ["Counting", "Attention", "Memory vs. record"])
        #expect(BriefEdits.moveTheme(&m, from: 0, to: 2) && m.brief.themes.map(\.title) == ["Attention", "Memory vs. record", "Counting"])
        #expect(!BriefEdits.moveTheme(&m, from: 1, to: 1) && !BriefEdits.moveTheme(&m, from: 1, to: 7))
        #expect(BriefEdits.removeTheme(&m, at: 0) && m.brief.themes.map(\.title) == ["Memory vs. record", "Counting"])
        #expect(!BriefEdits.removeTheme(&m, at: 5))
    }

    @Test func toneKeywordsAddRemove() {
        var m = ManifestFile()
        #expect(BriefEdits.addTone(&m, "Eerie calm") && BriefEdits.addTone(&m, "  Analogue "))
        #expect(m.brief.toneKeywords == ["Eerie calm", "Analogue"])
        #expect(!BriefEdits.addTone(&m, "eerie CALM"), "the same keyword under folding is not added twice")
        #expect(!BriefEdits.addTone(&m, "   "))
        #expect(BriefEdits.removeTone(&m, "Eerie calm") && m.brief.toneKeywords == ["Analogue"])
        #expect(!BriefEdits.removeTone(&m, "Eerie calm"))
    }

    @Test func referencesAddEditRemove() {
        var m = ManifestFile()
        #expect(!BriefEdits.addReference(&m, title: " ", year: "1999", note: "x"))
        #expect(BriefEdits.addReference(&m, title: "Primer", year: "2004", note: "Rules first"))
        #expect(BriefEdits.setReference(&m, at: 0, title: "Primer", year: "2004", note: "Rules first, explanations never"))
        #expect(m.brief.references == [BriefReference(title: "Primer", year: "2004", note: "Rules first, explanations never")])
        #expect(!BriefEdits.setReference(&m, at: 0, title: "", year: "x", note: "y"), "a reference keeps a title")
        #expect(BriefEdits.removeReference(&m, at: 0) && m.brief.references.isEmpty)
    }

    @Test func moodImagesNamedByTheCoreRule() {
        var m = ManifestFile()
        let name = moodImageName(id: BriefEdits.newMoodID(), ext: "heic")
        #expect(isMoodImageName(name))
        #expect(BriefEdits.addMood(&m, name: name) && m.brief.moodImages == [name])
        #expect(!BriefEdits.addMood(&m, name: name), "once")
        #expect(!BriefEdits.addMood(&m, name: "../x.png") && !BriefEdits.addMood(&m, name: "portrait.png") && !BriefEdits.addMood(&m, name: "mood-x.gif"))
        #expect(BriefEdits.removeMood(&m, name: name) && m.brief.moodImages.isEmpty)
        #expect(!BriefEdits.removeMood(&m, name: name))
    }

    @Test func theSwitchesWriteTheManifestContext() {
        var m = ManifestFile()
        for key in ContextPartKey.allCases {
            #expect(BriefEdits.setSwitch(&m, key, on: false))
            #expect(!BriefEdits.setSwitch(&m, key, on: false))
        }
        #expect(!m.context.brief && !m.context.world && !m.context.sheets && !m.context.canon && !m.context.ideas)
        #expect(BriefEdits.setSwitch(&m, .sheets, on: true) && m.context.sheets && !m.context.brief)
        #expect(m.encoded().contains("\"sheets\": true") && m.encoded().contains("\"brief\": false"))
    }

    @Test func editsKeepWhatThisVersionDoesNotKnow() throws {
        var m = try ManifestFile(decoding: "{\"format\":1,\"future\":{\"a\":1},\"brief\":{\"logline\":\"L\",\"mood\":\"kept\"},\"collections\":{\"Spin-off\":{\"note\":\"n\",\"colour\":\"red\"}}}")
        #expect(BriefEdits.setLogline(&m, "L2") && BriefEdits.setCollection(&m, folder: "Spin-off", note: "n2"))
        let text = m.encoded()
        #expect(text.contains("\"future\"") && text.contains("\"mood\": \"kept\"") && text.contains("\"colour\": \"red\""))
    }
}

@Suite struct WorldEditsTests {
    @Test func rulesAddEditDeleteMove() {
        var w = WorldFile()
        #expect(!WorldEdits.addRule(&w, text: "  "))
        #expect(WorldEdits.addRule(&w, text: "One.", id: "r1") && WorldEdits.addRule(&w, text: "Two.", id: "r2") && WorldEdits.addRule(&w, text: "Three.", id: "r3"))
        #expect(WorldEdits.setRule(&w, id: "r2", text: "Two, edited.") && w.rules.map(\.text) == ["One.", "Two, edited.", "Three."])
        #expect(!WorldEdits.setRule(&w, id: "r2", text: "Two, edited.") && !WorldEdits.setRule(&w, id: "r2", text: "") && !WorldEdits.setRule(&w, id: "zz", text: "x"))
        #expect(WorldEdits.moveRule(&w, id: "r3", onto: "r1") && w.rules.map(\.id) == ["r3", "r1", "r2"])
        #expect(WorldEdits.moveRule(&w, id: "r3", onto: "r2") && w.rules.map(\.id) == ["r1", "r2", "r3"])
        #expect(!WorldEdits.moveRule(&w, id: "r1", onto: "r1") && !WorldEdits.moveRule(&w, id: "r1", onto: "nope"))
        #expect(WorldEdits.deleteRule(&w, id: "r1") && w.rules.map(\.id) == ["r2", "r3"] && !WorldEdits.deleteRule(&w, id: "r1"))
    }

    @Test func eventsSheetsAndSources() {
        var w = WorldFile()
        #expect(!WorldEdits.addEvent(&w, label: "Day 1", title: " ", text: ""))
        #expect(WorldEdits.addEvent(&w, label: "Day 1", title: "Ada hears it", text: "On the roof.", id: "e1"))
        #expect(WorldEdits.setEvent(&w, id: "e1", label: "Day 1 · sunset") && w.events[0].label == "Day 1 · sunset" && w.events[0].title == "Ada hears it")
        #expect(WorldEdits.setEvent(&w, id: "e1", title: "Ada hears the signal", text: "T"))
        #expect(!WorldEdits.setEvent(&w, id: "e1", title: "Ada hears the signal"))
        #expect(WorldEdits.addEventSheet(&w, id: "e1", sheet: "b-ada") && WorldEdits.addEventSheet(&w, id: "e1", sheet: "b-paul"))
        #expect(!WorldEdits.addEventSheet(&w, id: "e1", sheet: "b-ada"))
        #expect(WorldEdits.removeEventSheet(&w, id: "e1", sheet: "b-paul") && w.events[0].sheets == ["b-ada"])
        w.events[0].sources = [SourceRef(script: "Main story/A.fountain", scene: "INT. ROOF - DAY", quote: "Hello")]
        #expect(!WorldEdits.removeEventSource(&w, id: "e1", at: 3))
        #expect(WorldEdits.removeEventSource(&w, id: "e1", at: 0) && w.events[0].sources.isEmpty)
        #expect(WorldEdits.deleteEvent(&w, id: "e1") && w.events.isEmpty)
    }

    @Test func aDanglingSheetIsKeptAndFlaggedAndTheGlossaryIsTheConceptSheets() {
        var bible = BibleFile()
        bible.entries = [
            entry("b-ada", .character, "ADA"), entry("c2", .concept, "The pattern", fields: [("definition", "Three long, two short.")]),
            entry("c1", .concept, "Étude"), entry("o1", .object, "Radio"),
        ]
        let event = WorldEvent(id: "e", sheets: ["b-ada", "gone"])
        let tags = WorldModel.tags(of: event, in: bible)
        #expect(tags.map(\.id) == ["b-ada", "gone"] && tags.map(\.isDangling) == [false, true] && tags[0].name == "ADA" && tags[1].name == nil)
        #expect(WorldModel.glossary(bible).map(\.name) == ["Étude", "The pattern"], "concept sheets only, folded alphabetical order")
        #expect(WorldModel.definition(of: bible.entries[1]) == "Three long, two short." && WorldModel.definition(of: bible.entries[2]) == "")
    }
}

@Suite struct RelationEditsTests {
    private func bible() -> BibleFile {
        var b = BibleFile()
        b.entries = [entry("a", .character, "MARA"), entry("b", .character, "JONAS"), entry("c", .location, "ROOFTOP")]
        return b
    }

    @Test func addEditRemove() {
        var b = bible()
        #expect(RelationEdits.add(&b, id: "a", target: "b", text: "Wary ally."))
        #expect(b.entries[0].relations == [BibleRelation(target: "b", text: "Wary ally.")])
        #expect(!RelationEdits.add(&b, id: "a", target: "b"), "once per target")
        #expect(!RelationEdits.add(&b, id: "a", target: "a"), "not to itself")
        #expect(!RelationEdits.add(&b, id: "a", target: "nobody") && !RelationEdits.add(&b, id: "nobody", target: "a"))
        #expect(RelationEdits.add(&b, id: "a", target: "c"))
        #expect(RelationEdits.setText(&b, id: "a", target: "b", text: "Wary ally. He brings her what she cannot explain."))
        #expect(!RelationEdits.setText(&b, id: "a", target: "b", text: "Wary ally. He brings her what she cannot explain."))
        #expect(!RelationEdits.setText(&b, id: "a", target: "zz", text: "x"))
        #expect(RelationEdits.remove(&b, id: "a", target: "b") && b.entries[0].relations.map(\.target) == ["c"])
        #expect(!RelationEdits.remove(&b, id: "a", target: "b"))
        #expect(b.entries[1].relations.isEmpty, "a relation lives on the sheet that holds it")
    }

    @Test func theTextIsBoundedAndTheListSurvivesAFileRoundTrip() throws {
        var b = bible()
        #expect(RelationEdits.add(&b, id: "a", target: "b", text: String(repeating: "x", count: 400)))
        #expect(b.entries[0].relations[0].text.utf16.count == maxBibleRelationLength)
        let back = try BibleFile(decoding: b.encoded())
        #expect(back.entries[0].relations == b.entries[0].relations)
    }
}

@Suite struct ProjectContextNamesTests {
    @Test func wholeWordsFoldedAndAliases() {
        var bible = BibleFile()
        bible.entries = [entry("a", .character, "MARA", aliases: ["Mademoiselle"]), entry("b", .character, "ADA"), entry("c", .location, "CAFÉ DU PORT")]
        func found(_ texts: [String]) -> [String] { ProjectContextNames.mentioned(in: texts, bible: bible) }
        #expect(found(["Mara looks up."]) == ["MARA"])
        #expect(found(["MARATHON runner"]) == [], "a name inside another word does not match")
        #expect(found(["Mara's radio"]) == ["MARA"], "an apostrophe ends the word")
        #expect(found(["mademoiselle!"]) == ["MARA"], "an alias counts, for the sheet's name")
        #expect(found(["au cafe du port, ada"]) == ["ADA", "CAFÉ DU PORT"], "accents and case folded, in the bible's order")
        #expect(found(["", "  "]) == [])
        #expect(found(["Mara", "ada"]) == ["MARA", "ADA"], "the selection and the scene are both read")
    }
}

@MainActor @Suite struct AssistantSeesModelTests {
    private func session(member: Bool) -> SessionModel {
        let s = SessionModel()
        if member { s.projectName = "P"; s.projectScriptPath = "Spin-off/Static.fountain" }
        s.manifest.brief.logline = "A courier hears a pattern."
        s.bible.entries = [entry("a", .character, "ADA", fields: [("role", "Hears at sunset.")])]
        s.world.rules = [WorldRule(id: "r", text: "Rule.")]
        return s
    }

    @Test func aLooseScriptSendsNoProject() {
        let s = session(member: false)
        #expect(s.projectContext(selection: "Ada", scene: "Ada") == nil && s.assistantSees(selection: "Ada", scene: "Ada") == nil)
    }

    @Test func thePanelModelIsTheBuildersOutputForTheSameInputs() throws {
        let s = session(member: true)
        let context = try #require(s.projectContext(selection: "Ada says hi", scene: "INT. ROOF - DAY"))
        let model = try #require(s.assistantSees(selection: "Ada says hi", scene: "INT. ROOF - DAY"))
        #expect(model.text == context.text)
        #expect(model.tokens == context.tokenEstimate)
        // The selection decides which sheets are relevant (and so the order): same function, same bytes.
        s.bible.entries.insert(entry("z", .character, "ZED", fields: [("role", "First in the bible.")]), at: 0)
        let a = try #require(s.projectContext(selection: "Ada", scene: ""))
        let b = try #require(s.projectContext(selection: "Zed", scene: ""))
        #expect(a.text != b.text)
        #expect(a.text.contains("[Sheets]\nADA (character)") && b.text.contains("[Sheets]\nZED (character)"))
    }

    @Test func rowsListEveryPartWithItsSwitchSizeAndText() throws {
        let s = session(member: true)
        s.manifest.context.world = false
        let model = try #require(s.assistantSees(selection: "", scene: ""))
        #expect(model.rows.map(\.key) == ContextPartKey.allCases)
        let byKey = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.key, $0) })
        #expect(byKey[.brief]?.enabled == true && byKey[.brief]?.hasContent == true && (byKey[.brief]?.tokens ?? 0) > 0)
        #expect(byKey[.world]?.enabled == false && byKey[.world]?.hasContent == true && !(byKey[.world]?.text.isEmpty ?? true))
        #expect(byKey[.canon]?.hasContent == false && byKey[.canon]?.tokens == 0 && byKey[.canon]?.text == "", "no canon yet: no part, the switch stays")
        #expect(byKey[.ideas]?.hasContent == false)
        #expect(!model.text.contains(byKey[.world]!.text), "an off part is not in the text")
        #expect(model.tokens == model.rows.filter(\.enabled).reduce(0) { $0 + $1.tokens })
        #expect(model.rows.allSatisfy { $0.share >= 0 && $0.share <= 1 })
        #expect(AssistantSeesModel.tokenLabel(4_180).contains("4") && AssistantSeesModel.shortTokenLabel(4_180).contains("4.2k"))
    }
}
