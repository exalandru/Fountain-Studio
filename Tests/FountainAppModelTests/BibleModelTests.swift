import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

/// Step 7: the Bible's derivations (appearances, suggestions, orphans, counts) and its edits, as pure functions.
@Suite struct BibleModelTests {
    static let script = "# ACT ONE\n\nINT. CAFE - DAY\n\nJULIE\nHi.\n\nMARC\nHello.\n\nEXT. STREET - NIGHT\n\nJULIE\nRun.\n\nINT. CAFE - NIGHT\n\nLA FILLE\nWho?\n\nEXT. ROOF - DAY\n\nMARC\nUp.\n"

    func analysis() -> ScriptAnalysis { ScriptAnalysis(text: Self.script) }

    func entry(_ id: String, _ kind: BibleEntryKind, _ name: String, aliases: [String] = []) -> BibleEntry {
        BibleEntry(id: id, kind: kind, name: name, aliases: aliases, updatedAt: 1)
    }

    // MARK: Appearances

    @Test func aCharacterAppearsInTheScenesWhereItSpeaks() {
        let a = BibleModel.appearances(of: entry("bib-j", .character, "Julie"), in: analysis())
        #expect(a.map(\.number) == ["1", "2"])
        #expect(a.map(\.lines) == [1, 1])
    }

    @Test func anAliasAddsItsScenes() {
        let plain = BibleModel.appearances(of: entry("bib-j", .character, "JULIE"), in: analysis())
        let aliased = BibleModel.appearances(of: entry("bib-j", .character, "JULIE", aliases: ["la fille"]), in: analysis())
        #expect(plain.count == 2)
        #expect(aliased.map(\.number) == ["1", "2", "3"], "LA FILLE speaks in scene 3 only")
        #expect(aliased.map(\.sceneIndex) == [0, 1, 2])
    }

    @Test func aLocationAppearsInTheScenesOfItsNames() {
        let cafe = BibleModel.appearances(of: entry("bib-c", .location, "CAFE"), in: analysis())
        #expect(cafe.map(\.number) == ["1", "3"])
        let both = BibleModel.appearances(of: entry("bib-c", .location, "CAFE", aliases: ["roof"]), in: analysis())
        #expect(both.map(\.number) == ["1", "3", "4"])
    }

    @Test func anObjectOrANotionHasNoCounterpartInTheParse() {
        #expect(BibleModel.appearances(of: entry("bib-o", .object, "CAFE"), in: analysis()).isEmpty)
        #expect(BibleModel.appearances(of: entry("bib-n", .concept, "JULIE"), in: analysis()).isEmpty)
    }

    @Test func appearancesCarryWhatTheListNeeds() throws {
        let a = try #require(BibleModel.appearances(of: entry("bib-m", .character, "MARC"), in: analysis()).first)
        let scene = analysis().scenes[a.sceneIndex]
        #expect(a.offset == scene.offset)
        #expect(a.length == scene.length)
        #expect(a.title == scene.title)
    }

    // MARK: Suggestions, orphans, counts

    @Test func namesWithoutASheetAreSuggestedInScriptOrder() {
        var bible = BibleFile(entries: [entry("bib-j", .character, "JULIE")])
        #expect(BibleModel.suggestions(bible, analysis(), kind: .character) == ["MARC", "LA FILLE"])
        bible.entries.append(entry("bib-m", .character, "X", aliases: ["marc"]))
        #expect(BibleModel.suggestions(bible, analysis(), kind: .character) == ["LA FILLE"], "an alias covers the name")
        #expect(BibleModel.suggestions(bible, analysis(), kind: .location) == ["CAFE", "STREET", "ROOF"])
        #expect(BibleModel.suggestions(bible, analysis(), kind: .object).isEmpty)
    }

    @Test func aSheetOfAnotherKindDoesNotVouchForTheName() {
        let bible = BibleFile(entries: [entry("bib-l", .location, "JULIE")])
        #expect(BibleModel.suggestions(bible, analysis(), kind: .character).contains("JULIE"))
    }

    @Test func aSheetWhoseNamesLeftTheScriptIsAnOrphanButNotAnObject() {
        let a = analysis()
        #expect(BibleModel.isOrphan(entry("1", .character, "GHOST"), a))
        #expect(!BibleModel.isOrphan(entry("2", .character, "GHOST", aliases: ["Marc"]), a))
        #expect(!BibleModel.isOrphan(entry("3", .object, "GHOST"), a))
        #expect(BibleModel.isOrphan(entry("4", .location, "ATTIC"), a))
    }

    @Test func countsAreSheetsPlusSuggestionsAndNotesAreSheetsOnly() {
        let bible = BibleFile(entries: [
            entry("1", .character, "JULIE"), entry("2", .character, "GHOST"), entry("3", .object, "KEY"), entry("4", .concept, "FATE"),
        ])
        let counts = BibleModel.counts(bible, analysis())
        #expect(counts[.characters] == 4, "JULIE, GHOST, then MARC and LA FILLE")
        #expect(counts[.locations] == 3)
        #expect(counts[.notes] == 2)
    }

    // MARK: Cards

    @Test func cardsListSheetsThenSuggestionsAndSearchFoldsAccents() throws {
        var julie = entry("bib-j", .character, "JULIE", aliases: ["Éléonore"])
        julie.fields["wants"] = "To leave."
        julie.fields["role"] = ""
        let bible = BibleFile(entries: [julie, entry("bib-z", .character, "ZED")])
        let cards = BibleModel.cards(bible, analysis(), tab: .characters)
        #expect(cards.map(\.name) == ["JULIE", "ZED", "MARC", "LA FILLE"])
        #expect(cards.map(\.isSuggestion) == [false, false, true, true])
        #expect(cards[0].summary == "To leave.", "the first field that is not empty")
        #expect(cards[0].sceneCount == 2)
        #expect(cards[1].orphaned)
        let found = BibleModel.cards(bible, analysis(), tab: .characters, search: "eleonore")
        #expect(found.map(\.name) == ["JULIE"], "an alias matches, accents ignored")
        #expect(BibleModel.cards(bible, analysis(), tab: .characters, search: "to leave").map(\.name) == ["JULIE"], "the prose matches")
    }

    @Test func theNotesTabHoldsObjectsAndNotionsOnly() {
        let bible = BibleFile(entries: [entry("1", .object, "KEY"), entry("2", .concept, "FATE"), entry("3", .character, "JULIE")])
        #expect(BibleModel.cards(bible, analysis(), tab: .notes).map(\.name) == ["KEY", "FATE"])
    }

    // MARK: Edits

    @Test func addingUsesTheScriptsSpellingAndNeverMakesTwoSheetsForOneName() {
        var bible = BibleFile()
        let id = BibleEdits.add(&bible, kind: .character, name: "  julie ", analysis: analysis(), id: "bib-1", at: 5)
        #expect(id == "bib-1")
        #expect(bible.entries.map(\.name) == ["JULIE"])
        #expect(bible.entries[0].updatedAt == 5)
        #expect(BibleEdits.add(&bible, kind: .character, name: "Julie", analysis: analysis(), id: "bib-2") == "bib-1", "returns the existing sheet")
        #expect(bible.entries.count == 1)
        #expect(BibleEdits.add(&bible, kind: .character, name: "   ", analysis: analysis()) == nil)
        // The same name as a location is a different sheet.
        #expect(BibleEdits.add(&bible, kind: .location, name: "Julie", analysis: analysis(), id: "bib-3") == "bib-3")
    }

    @Test func aliasesAreFoldedUniqueAndNeverTheSheetsName() {
        var bible = BibleFile(entries: [entry("a", .character, "ALICE")])
        #expect(BibleEdits.addAlias(&bible, id: "a", alias: "La Fille"))
        #expect(!BibleEdits.addAlias(&bible, id: "a", alias: "la  fille"), "same alias, case ignored")
        #expect(!BibleEdits.addAlias(&bible, id: "a", alias: "alice"), "the sheet's own name")
        #expect(!BibleEdits.addAlias(&bible, id: "a", alias: "  "))
        #expect(bible.entries[0].aliases == ["La Fille"])
        #expect(BibleEdits.removeAlias(&bible, id: "a", alias: "LA FILLE"))
        #expect(bible.entries[0].aliases.isEmpty)
        #expect(!BibleEdits.removeAlias(&bible, id: "a", alias: "LA FILLE"))
    }

    @Test func renamingAnAliasToTheNameDropsTheAlias() {
        var bible = BibleFile(entries: [entry("a", .character, "ALICE", aliases: ["ALIX"])])
        #expect(BibleEdits.rename(&bible, id: "a", to: " alix ", at: 9))
        #expect(bible.entries[0].name == "alix")
        #expect(bible.entries[0].aliases.isEmpty)
        #expect(!BibleEdits.rename(&bible, id: "a", to: "alix"))
        #expect(!BibleEdits.rename(&bible, id: "a", to: "  "))
    }

    @Test func fieldsAreLimitedToTheKindAndEmptyTextRemovesThem() {
        var bible = BibleFile(entries: [entry("a", .character, "ALICE")])
        #expect(BibleEdits.setField(&bible, id: "a", field: "wants", text: "Out.\nNow."))
        #expect(bible.entries[0].fields["wants"] == "Out.\nNow.")
        #expect(!BibleEdits.setField(&bible, id: "a", field: "wants", text: "Out.\nNow."), "no change, no edit")
        #expect(!BibleEdits.setField(&bible, id: "a", field: "atmosphere", text: "x"), "not a field of a character")
        #expect(BibleEdits.setField(&bible, id: "a", field: "wants", text: ""))
        #expect(bible.entries[0].fields["wants"] == nil)
        #expect(BibleEdits.setField(&bible, id: "a", field: "role", text: String(repeating: "x", count: 5_000)))
        #expect(bible.entries[0].fields["role"]?.utf16.count == maxBibleFieldLength)
    }

    @Test func aFullBibleRefusesANewSheet() {
        var bible = BibleFile(entries: (0..<maxBibleEntries).map { entry("bib-\($0)", .object, "O\($0)") })
        #expect(BibleEdits.add(&bible, kind: .object, name: "One more", analysis: analysis()) == nil)
        #expect(bible.entries.count == maxBibleEntries)
    }

    @Test func deletingReturnsTheSheetSoTheCallerCanRemoveItsPicture() {
        var bible = BibleFile(entries: [entry("a", .character, "ALICE")])
        bible.entries[0].image = "a.heic"
        #expect(BibleEdits.delete(&bible, id: "a")?.image == "a.heic")
        #expect(bible.entries.isEmpty)
        #expect(BibleEdits.delete(&bible, id: "a") == nil)
    }

    @Test func editingKeepsTheUnknownFieldsOfEverySheet() throws {
        let text = "{\"format\":1,\"keep\":1,\"entries\":[{\"id\":\"bib-a\",\"kind\":\"character\",\"name\":\"ALICE\",\"mood\":[1,2]}]}"
        var bible = try BibleFile(decoding: text)
        BibleEdits.addAlias(&bible, id: "bib-a", alias: "ALIX")
        BibleEdits.setField(&bible, id: "bib-a", field: "role", text: "Lead")
        let out = bible.encoded()
        #expect(out.contains("\"mood\""))
        #expect(out.contains("\"keep\": 1"))
        #expect(try BibleFile(decoding: out).encoded() == out)
    }

    @Test func theTabOfAKind() {
        #expect(BibleTab(kind: .character) == .characters)
        #expect(BibleTab(kind: .location) == .locations)
        #expect(BibleTab(kind: .object) == .notes)
        #expect(BibleTab(kind: .concept) == .notes)
    }
}
