import Foundation
import Testing

import FountainCore

// Ported from test/unit/repetition.test.ts (all 13 cases).

private func views(_ source: String) -> [SceneView] {
    parseScreenplay(source).scenes.map(SceneView.init)
}

/// One of each case the report has to tell apart: a verbal tic spread over three speeches, an
/// action formula reused, a line two characters share, plus headings and transitions.
private let source = """
    INT. LABO - NUIT

    Alice pousse la porte et reste sur le seuil.

    ALICE
    Je te le dis franchement, \u{E7}a ne tiendra pas.

    BOB
    Les serveurs tiennent depuis six mois.

    CUT TO:

    EXT. RUE - JOUR

    Bob pousse la porte et reste sur le seuil.

    ALICE
    Je te le dis franchement, il faut tout couper.

    CUT TO:

    INT. LABO - NUIT

    Chlo\u{E9} regarde les serveurs sans rien dire.

    ALICE
    Je te le dis franchement, tu exag\u{E8}res.

    CHLOE
    Les serveurs tiennent depuis six mois.

    """

@Suite struct RepetitionTests {
    static let report = findRepeatedPhrases(views(source))

    private func find(_ phrase: String) -> RepeatedPhrase? {
        Self.report.phrases.first { exactlyEqual($0.phrase, phrase) }
    }

    @Test func reportsAPhraseRepeatedWordForWordMostRepeatedFirst() {
        let first = Self.report.phrases[0]
        #expect(first.phrase == "je te le dis franchement")
        #expect(first.total == 3)
        #expect(first.scope == .dialogue)
        #expect(Self.report.wordCount > 40)
        #expect(!Self.report.truncated)
    }

    @Test func reportsTheWholeRepeatedPhraseNotEveryLengthInsideIt() {
        #expect(Self.report.phrases.filter { $0.phrase.contains("te le dis") }.count == 1)
        #expect(find("te le dis franchement") == nil)
        #expect(find("je te le dis") == nil)
    }

    @Test func tellsACharactersSignatureFromTheWritersOwnTic() throws {
        let tic = try #require(find("je te le dis franchement"))
        #expect(tic.attribution == .signature)
        #expect(tic.speakers == ["ALICE"])
        let shared = try #require(find("les serveurs tiennent depuis six mois"))
        #expect(shared.attribution == .spread)
        #expect(shared.speakers == ["BOB", "CHLOE"])
    }

    @Test func keepsDialogueAndActionApartAndReportsAnActionFormulaAsSpread() throws {
        let formula = try #require(find("pousse la porte et reste sur le seuil"))
        #expect(formula.scope == .action)
        #expect(formula.total == 2)
        #expect(formula.speakers.isEmpty)
        #expect(formula.attribution == .spread)
        #expect(Self.report.phrases.allSatisfy { $0.scope == .dialogue || $0.scope == .action })
    }

    @Test func ignoresWhatRepeatsByDesign() {
        for phrase in Self.report.phrases {
            #expect(!phrase.phrase.contains("labo"))
            #expect(!phrase.phrase.contains("cut to"))
        }
    }

    @Test func measuresHowFarApartTheRepeatsSitInScenes() {
        #expect(find("je te le dis franchement")?.span == 2)
        #expect(find("pousse la porte et reste sur le seuil")?.span == 1)
    }

    @Test func pointsAtEachOccurrenceWithTheSceneAndTheBlockItSitsIn() throws {
        let tic = try #require(find("je te le dis franchement"))
        #expect(tic.occurrences.count == 3)
        let first = tic.occurrences[0]
        #expect(first.sceneNumber == "1")
        #expect(first.heading == "INT. LABO - NUIT")
        #expect(first.sceneIndex == 1)
        #expect(first.speaker == "ALICE")
        #expect(first.text.contains("\u{E7}a ne tiendra pas"))
        #expect(first.range.to > first.range.from)
        let slice = String(decoding: Array(source.utf16)[first.range.from..<first.range.to], as: UTF16.self)
        #expect(slice.contains("franchement"))
    }

    @Test func neverSpansTwoBlocksHoweverTheWordsLineUpAcrossThem() {
        for phrase in Self.report.phrases { #expect(!phrase.phrase.contains("dire je te")) }
    }

    @Test func honoursTheThresholdsItIsGiven() {
        #expect(findRepeatedPhrases(views(source), options: RepetitionOptions(minOccurrences: 3)).phrases.count == 1)
        #expect(findRepeatedPhrases(views(source), options: RepetitionOptions(minLength: 20)).phrases.isEmpty)
        #expect(!findRepeatedPhrases(views(source), options: RepetitionOptions(minLength: 0)).phrases.isEmpty)
    }

    @Test func hasNothingToSayAboutAnEmptyOrUnrepetitiveScreenplay() {
        let empty = findRepeatedPhrases([])
        #expect(empty.phrases.isEmpty && empty.wordCount == 0)
        let once = findRepeatedPhrases(views("INT. LABO - NUIT\n\nAlice attend seule dans le couloir d\u{E9}sert.\n"))
        #expect(once.phrases.isEmpty)
        #expect(once.wordCount == 7)
    }

    @Test func rebuildsAPassageLongerThanTheWindowIntoASingleFinding() {
        let block = "Il pousse la porte, regarde le couloir vide et referme derri\u{E8}re lui sans bruit."
        let text = [1, 2, 3].map { "INT. COULOIR \($0) - NUIT\n\n\(block)\n" }.joined(separator: "\n")
        let phrases = findRepeatedPhrases(views(text)).phrases
        #expect(phrases.count == 1)
        #expect(phrases[0].total == 3)
        #expect(phrases[0].length > 10)
        #expect(phrases[0].phrase.contains("sans bruit"))
    }

    @Test func stillFindsTheRepetitionWhenAPhraseFillsMostOfTheScreenplay() {
        let text = (0..<12).map { "INT. LIEU \($0) - JOUR\n\nMARC\nRien ne se passe comme pr\u{E9}vu ici.\n" }.joined(separator: "\n")
        let phrases = findRepeatedPhrases(views(text)).phrases
        #expect(phrases.count == 1)
        #expect(phrases[0].total == 12)
        #expect(phrases[0].attribution == .signature)
        #expect(phrases[0].speakers == ["MARC"])
    }

    @Test func reportsTheTrueCountWhileBoundingTheOccurrencesItHandsOut() {
        let text = (0..<60).map { "INT. LIEU \($0) - JOUR\n\nMARC\nRien ne se passe comme pr\u{E9}vu ici.\n" }.joined(separator: "\n")
        let phrase = findRepeatedPhrases(views(text)).phrases[0]
        #expect(phrase.total == 60)
        #expect(phrase.occurrences.count <= 30)
    }
}
