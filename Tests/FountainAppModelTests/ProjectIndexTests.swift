import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

/// Plan step 3a, the pure part: the cross-script index and the Bible's facts over it. A single analysis is an
/// index of one, so the loose-script answers are the index answers.
@Suite struct ProjectIndexTests {
    static let main = "INT. CAFE - DAY\n\nJULIE\nHi.\n\nMARC\nHello.\n\nEXT. STREET - NIGHT\n\nJULIE\nRun.\n"
    static let spin = "INT. CAFE - NIGHT\n\nJULIE\nAgain.\n\nLUC\nYes.\n\nINT. ROOF - DAY\n\nLUC\nUp.\n"

    static func index() -> ProjectIndex {
        ProjectIndex(scripts: [
            ProjectIndexScript(path: "Main/main.fountain", name: "main", collection: "Main", analysis: ScriptAnalysis(text: main)),
            ProjectIndexScript(path: "Spin/spin.fountain", name: "spin", collection: "Spin", analysis: ScriptAnalysis(text: spin)),
        ])
    }

    func entry(_ id: String, _ kind: BibleEntryKind, _ name: String, aliases: [String] = []) -> BibleEntry {
        BibleEntry(id: id, kind: kind, name: name, aliases: aliases, updatedAt: 1)
    }

    @Test func appearancesAreGroupedByScriptInTheOrderOfTheIndexWithTheirScenes() {
        let groups = BibleModel.appearances(of: entry("j", .character, "Julie"), in: Self.index())
        #expect(groups.map(\.path) == ["Main/main.fountain", "Spin/spin.fountain"])
        #expect(groups.map(\.name) == ["main", "spin"] && groups.map(\.collection) == ["Main", "Spin"])
        #expect(groups[0].appearances.map(\.number) == ["1", "2"])
        #expect(groups[1].appearances.map(\.number) == ["1"])
        #expect(groups.flatMap(\.appearances).map(\.lines) == [1, 1, 1])
    }

    @Test func aScriptWhereTheSheetDoesNotAppearHasNoGroup() {
        let groups = BibleModel.appearances(of: entry("m", .character, "MARC"), in: Self.index())
        #expect(groups.map(\.name) == ["main"])
        #expect(BibleModel.appearances(of: entry("l", .location, "ROOF"), in: Self.index()).map(\.name) == ["spin"])
        #expect(BibleModel.appearances(of: entry("n", .concept, "JULIE"), in: Self.index()).isEmpty)
    }

    @Test func suggestionsAreTheNamesUsedInAnyScriptWithoutASheet() {
        let bible = BibleFile(entries: [entry("j", .character, "JULIE")])
        #expect(BibleModel.suggestions(bible, Self.index(), kind: .character) == ["MARC", "LUC"])
        #expect(BibleModel.suggestions(BibleFile(), Self.index(), kind: .location) == ["CAFE", "STREET", "ROOF"], "CAFE once, in the order the scripts introduce them")
        let covered = BibleFile(entries: [entry("l", .character, "LUCAS", aliases: ["luc"])])
        #expect(!BibleModel.suggestions(covered, Self.index(), kind: .character).contains("LUC"), "an alias covers a name of another script")
    }

    @Test func aSheetIsOrphanedOnlyWhenNoScriptOfTheProjectUsesItsNames() {
        #expect(!BibleModel.isOrphan(entry("l", .character, "LUC"), Self.index()), "used in the spin-off only")
        #expect(BibleModel.isOrphan(entry("z", .character, "ZED"), Self.index()))
        #expect(!BibleModel.isOrphan(entry("n", .concept, "ZED"), Self.index()))
    }

    @Test func cardsAndCountsAddUpTheScriptsOfTheProject() {
        let bible = BibleFile(entries: [entry("j", .character, "JULIE")])
        let cards = BibleModel.cards(bible, Self.index(), tab: .characters)
        #expect(cards.map(\.name) == ["JULIE", "MARC", "LUC"])
        #expect(cards.map(\.sceneCount) == [3, 1, 2])
        #expect(BibleModel.counts(bible, Self.index())[.characters] == 3)
        #expect(BibleModel.counts(bible, Self.index())[.locations] == 3)
    }

    @Test func aSingleAnalysisIsAnIndexOfOne() {
        let analysis = ScriptAnalysis(text: Self.main)
        let one = ProjectIndex(single: analysis)
        let bible = BibleFile(entries: [entry("j", .character, "JULIE"), entry("c", .location, "CAFE")])
        #expect(BibleModel.cards(bible, analysis, tab: .characters) == BibleModel.cards(bible, one, tab: .characters))
        #expect(BibleModel.counts(bible, analysis) == BibleModel.counts(bible, one))
        #expect(BibleModel.suggestions(bible, analysis, kind: .character) == BibleModel.suggestions(bible, one, kind: .character))
        let julie = bible.entries[0]
        #expect(BibleModel.appearances(of: julie, in: analysis) == BibleModel.appearances(of: julie, in: one).first?.appearances)
        #expect(BibleModel.isOrphan(julie, analysis) == BibleModel.isOrphan(julie, one))
    }

    @Test func theIndexHelpers() {
        let index = Self.index()
        #expect(ProjectIndex.displayName(of: "Spin/Static - Ep. 1.fountain") == "Static - Ep. 1")
        #expect(ProjectIndex.displayName(of: "x.fountain") == "x")
        #expect(index.script(at: "Spin/spin.fountain")?.name == "spin" && index.script(at: "nope") == nil)
        let live = ScriptAnalysis(text: "INT. LIVE - DAY\n\nZED\nHi.\n")
        let replaced = index.replacing(path: "Spin/spin.fountain", with: live)
        #expect(replaced.script(at: "Spin/spin.fountain")?.analysis == live && replaced.scripts.count == 2)
        #expect(replaced.script(at: "Main/main.fountain")?.analysis == index.scripts[0].analysis)
        #expect(index.replacing(path: "nope", with: live) == index)
    }

    @MainActor @Test func aWindowsBibleIndexUsesItsOwnLiveTextOnceItHasOne() async {
        let session = SessionModel()
        #expect(session.bibleIndex.scripts.count == 1 && session.bibleIndex.scripts[0].path == "", "a loose script: itself")
        session.projectName = "P"
        session.projectScriptPath = "Spin/spin.fountain"
        session.projectIndex = Self.index()
        #expect(session.isProjectMember)
        #expect(session.bibleIndex == Self.index(), "no live analysis yet: the index as it is")
        let live = "INT. LIVE - DAY\n\nZED\nHi.\n"
        await session.analyzeNow(LexDocument(text: live))
        #expect(session.bibleIndex.script(at: "Spin/spin.fountain")?.analysis.characters.map(\.name) == ["ZED"])
        #expect(session.bibleIndex.script(at: "Main/main.fountain")?.analysis == Self.index().scripts[0].analysis)
    }
}
