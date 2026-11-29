import Foundation
import Testing

import FountainCore

// Port of test/unit/parse.test.ts. The reference corpus is a French screenplay on purpose
// (accented capitals, typographic apostrophes, French times of day).

private func complet() throws -> String { try Resources.fixtureText("complet") }

@Suite struct ParseHeadingTests {
    @Test func splitsPrefixLocationAndTimeOfDay() {
        let h = parseHeading("INT. CIN\u{C9}MA LE ROYAL - HALL - JOUR")
        #expect(h.intExt == .int)
        #expect(u(h.location) == u("CIN\u{C9}MA LE ROYAL - HALL"))
        #expect(u(h.timeOfDay) == u("JOUR"))
    }

    @Test func recognisesIntExtAsMixed() {
        #expect(parseHeading("INT./EXT. CAR - NIGHT").intExt == .intExt)
        #expect(parseHeading("I/E. CAR - NIGHT").intExt == .intExt)
    }

    @Test func doesNotMistakeASubLocationForATimeOfDay() {
        let h = parseHeading("INT. HOUSE - KITCHEN")
        #expect(h.intExt == .int)
        #expect(u(h.location) == u("HOUSE - KITCHEN"))
        #expect(h.timeOfDay == nil)
    }

    @Test func recognisesACompoundTimeOfDay() {
        #expect(u(parseHeading("EXT. BEACH - LATE AT NIGHT").timeOfDay) == u("LATE AT NIGHT"))
    }

    @Test func acceptsTimesOfDayWrittenWithoutAccents() {
        #expect(u(parseHeading("EXT. TOIT - CREPUSCULE").timeOfDay) == u("CREPUSCULE"))
    }

    @Test func recognisesTheTimesAFrenchScreenplayActuallyWrites() {
        let midi = parseHeading("EXT. M\u{C9}GALOPOLE - MIDI")
        #expect(midi.intExt == .ext)
        #expect(u(midi.location) == u("M\u{C9}GALOPOLE"))
        #expect(u(midi.timeOfDay) == u("MIDI"))

        let tombee = parseHeading("EXT. M\u{C9}GALOPOLE - REMPARTS - NUIT TOMB\u{C9}E")
        #expect(u(tombee.location) == u("M\u{C9}GALOPOLE - REMPARTS"))
        #expect(u(tombee.timeOfDay) == u("NUIT TOMB\u{C9}E"))

        #expect(u(parseHeading("INT. BUREAU - PETIT MATIN").timeOfDay) == u("PETIT MATIN"))
        #expect(u(parseHeading("INT. BUREAU - MINUIT").timeOfDay) == u("MINUIT"))
        #expect(u(parseHeading("EXT. ROOF - NOON").timeOfDay) == u("NOON"))
    }

    @Test func givesTheSameLocationWhateverTheHour() {
        #expect(
            u(parseHeading("EXT. M\u{C9}GALOPOLE - REMPARTS - JOUR").location)
                == u(parseHeading("EXT. M\u{C9}GALOPOLE - REMPARTS - MINUIT").location))
    }

    @Test func handlesAHeadingWithNoTimeOfDay() {
        let h = parseHeading("INT. KITCHEN")
        #expect(h.intExt == .int)
        #expect(u(h.location) == u("KITCHEN"))
        #expect(h.timeOfDay == nil)
    }
}

@Suite struct ClassifyTimeOfDayTests {
    @Test func classifiesTimesOfDayInBothLanguages() {
        #expect(classifyTimeOfDay("JOUR") == .day)
        #expect(classifyTimeOfDay("DAY") == .day)
        #expect(classifyTimeOfDay("AUBE") == .day)
        #expect(classifyTimeOfDay("NUIT") == .night)
        #expect(classifyTimeOfDay("NIGHT") == .night)
        #expect(classifyTimeOfDay("CR\u{C9}PUSCULE") == .night)
        #expect(classifyTimeOfDay("CONTINU") == .other)
        #expect(classifyTimeOfDay(nil) == .other)
    }
}

@Suite struct CountWordsTests {
    @Test func countsWordsContainingApostrophesAndHyphens() {
        #expect(countWords("C'est un apr\u{E8}s-midi d'\u{E9}t\u{E9}") == 4)
    }

    @Test func ignoresStandalonePunctuation() {
        #expect(countWords("Yes ! No ? ...") == 2)
    }
}

@Suite struct ParseTitlePageTests {
    @Test func collectsTheFieldsIncludingMultiLineValues() throws {
        let t = parseScreenplay(try complet()).titlePage
        #expect(t.fields["title"].map { u($0) } == u(["_**LA DERNI\u{C8}RE S\u{C9}ANCE**_", "Court m\u{E9}trage"]))
        #expect(t.fields["credit"].map { u($0) } == u(["\u{C9}crit par"]))
        #expect(t.fields["author"].map { u($0) } == u(["Claire Vasseur"]))
        #expect(t.fields["draft date"].map { u($0) } == u(["12 mars 2026"]))
    }

    @Test func returnsAnEmptyTitlePageWhenTheScreenplayHasNone() {
        let t = parseScreenplay("INT. KITCHEN - DAY\n\nShe walks in.").titlePage
        #expect(t.fields.count == 0)
        #expect(t.lineCount == 0)
    }
}

@Suite struct ParseScenesTests {
    @Test func numbersTheScenesAndKeepsDeclaredNumbers() throws {
        let scenes = parseScreenplay(try complet()).scenes
        #expect(scenes.map { u($0.number) } == u(["1", "2", "3", "4", "5", "6"]))
        #expect(u(scenes[0].declaredNumber) == u("1"))
        #expect(scenes[3].declaredNumber == nil)
    }

    @Test func extractsLocationsAndTimesOfDay() throws {
        let scenes = parseScreenplay(try complet()).scenes
        #expect(u(scenes[0].location) == u("CIN\u{C9}MA LE ROYAL - HALL"))
        #expect(u(scenes[0].timeOfDay) == u("JOUR"))
        #expect(scenes[2].intExt == .ext)
        #expect(u(scenes[2].timeOfDay) == u("AUBE"))
    }

    @Test func attachesTheSynopsisToItsScene() throws {
        let scenes = parseScreenplay(try complet()).scenes
        #expect(u(scenes[0].synopsis) == u("Julie apprend la nouvelle par une affiche."))
    }

    @Test func recordsEachScenesSectionPath() throws {
        let scenes = parseScreenplay(try complet()).scenes
        #expect(u(scenes[0].sectionPath) == u(["ACTE I", "S\u{E9}quence 1 \u{2014} L\u{2019}annonce"]))
        #expect(u(scenes[3].sectionPath) == u(["ACTE II"]))
    }

    @Test func includesTheHeadingAmongTheScenesElements() {
        let scenes = parseScreenplay("INT. A - DAY\n\nShe walks in.").scenes
        #expect(scenes[0].elements[0].kind == .sceneHeading)
        #expect(scenes[0].elements[1].kind == .action)
    }

    @Test func createsNoSceneForTextPrecedingTheFirstHeading() {
        let s = parseScreenplay("A stray note.\n\nINT. A - DAY")
        #expect(s.scenes.count == 1)
        #expect(s.elements[0].kind == .action)
    }
}

@Suite struct ParseSectionsTests {
    @Test func buildsTheHierarchy() throws {
        let sections = parseScreenplay(try complet()).sections
        #expect(sections.map { u($0.title) } == u(["ACTE I", "ACTE II"]))
        #expect(sections[0].children.map { u($0.title) } == u(["S\u{E9}quence 1 \u{2014} L\u{2019}annonce"]))
    }

    @Test func attachesASectionsSynopsis() throws {
        let sections = parseScreenplay(try complet()).sections
        #expect(u(sections[0].synopsis) == u("L\u{2019}acte o\u{F9} Julie d\u{E9}couvre que le cin\u{E9}ma va fermer."))
    }

    @Test func attachesScenesToTheNearestSection() throws {
        let sections = parseScreenplay(try complet()).sections
        #expect(sections[0].children[0].sceneIndexes == [0, 1, 2])
    }

    @Test func unwindsCorrectlyFromTripleHashBackToSingle() {
        let sections = parseScreenplay("# A\n\n## B\n\n### C\n\n# D").sections
        #expect(sections.map { u($0.title) } == u(["A", "D"]))
        #expect(u(sections[0].children[0].children[0].title) == u("C"))
    }
}

@Suite struct ParseCharactersTests {
    @Test func countsSpeechesAndWords() throws {
        let julie = parseScreenplay(try complet()).characters["JULIE"]
        #expect(julie?.speeches == 4)
        #expect((julie?.words ?? 0) > 0)
    }

    @Test func leavesExtensionsOutOfTheName() throws {
        let characters = parseScreenplay(try complet()).characters
        #expect(characters.contains("MARC"))
        #expect(!characters.contains("MARC (V.O.)"))
    }

    @Test func linksEachDialogueToItsSpeaker() {
        let elements = parseScreenplay("INT. A - DAY\n\nJULIE\nHello.\n\nMARC\nHi.").elements
        let dialogues = elements.filter { $0.kind == .dialogue }
        #expect(dialogues.map { u($0.speaker) } == [u("JULIE"), u("MARC")])
    }

    @Test func linksCharactersToTheScenesWhereTheySpeak() throws {
        #expect(parseScreenplay(try complet()).characters["JULIE"]?.sceneIndexes.contains(0) == true)
    }
}

@Suite struct ParseLocationsTests {
    @Test func deduplicatesLocationsAndCountsOccurrences() throws {
        #expect(parseScreenplay(try complet()).locations["RUE DU ROYAL"]?.count == 2)
    }

    @Test func flagsLocationsSeenBothInsideAndOutside() {
        let locations = parseScreenplay(
            "INT. GARAGE - DAY\n\nA.\n\nEXT. GARAGE - NIGHT\n\nB.\n\nINT. CELLAR - DAY\n\nC."
        ).locations
        #expect(locations["GARAGE"]?.mixed == true)
        #expect(locations["CELLAR"]?.mixed == false)
    }
}

@Suite struct ParseAnnotationsTests {
    @Test func collectsAnnotationsWithoutTurningThemIntoElements() throws {
        let s = parseScreenplay(try complet())
        #expect(s.annotations.contains { $0.kind == .note })
        #expect(s.annotations.contains { $0.kind == .boneyard })
        #expect(!s.elements.contains { $0.text.contains("V\u{E9}rifier si cette sc\u{E8}ne") })
    }

    @Test func excludesBoneyardContentFromTheText() {
        let elements = parseScreenplay(
            "INT. A - DAY\n\n/*\nJULIE\nI will not leave.\n*/\n\nShe leaves."
        ).elements
        #expect(!elements.contains { $0.text.contains("I will not leave") })
        #expect(elements.contains { u($0.text) == u("She leaves.") })
    }

    @Test func keepsTheTextSurroundingAnInlineNote() {
        // The note is replaced by as many spaces as it occupied, which keeps offsets exact.
        let elements = parseScreenplay("He walks in. [[revisit]] He leaves.").elements
        #expect(u(elements[0].text) == u("He walks in." + String(repeating: " ", count: 12) + " He leaves."))
    }

    @Test func preservesOffsetsDespiteMasking() {
        let source = "INT. A - DAY\n\n[[note]]\n\nShe walks in."
        let s = parseScreenplay(source)
        let action = s.elements.first { u($0.text) == u("She walks in.") }
        #expect(action != nil)
        let units = Array(source.utf16)
        let slice = units[(action?.range.from ?? 0)..<(action?.range.to ?? 0)]
        #expect(Array(slice) == u("She walks in."))
    }

    @Test func reportsAnUnterminatedBoneyard() {
        let d = parseScreenplay("INT. A - DAY\n\n/* never closed").diagnostics
        #expect(d.contains { $0.code == .unterminatedBoneyard })
    }

    @Test func reportsADuplicateSceneNumberWithItsParameters() {
        let d = parseScreenplay("INT. A - DAY #1#\n\nA.\n\nINT. B - DAY #1#\n\nB.").diagnostics
        let duplicate = d.first { $0.code == .duplicateSceneNumber }
        #expect(duplicate != nil)
        #expect(duplicate?.params == ["number": .string("1"), "line": .int(1)])
    }
}

@Suite struct ParseGroupingTests {
    @Test func mergesContiguousActionLinesIntoASingleElement() {
        let actions = parseScreenplay("He walks in.\nHe looks around.\n\nHe leaves.").elements
            .filter { $0.kind == .action }
        #expect(actions.count == 2)
        #expect(u(actions[0].text) == u("He walks in.\nHe looks around."))
        #expect(actions[0].lineCount == 2)
        #expect(u(actions[0].inline.map(\.text).joined()) == u("He walks in.\nHe looks around."))
    }

    @Test func mergesTheLinesOfASingleSpeech() {
        let dialogues = parseScreenplay("JULIE\nOne line.\nAnother.").elements.filter { $0.kind == .dialogue }
        #expect(dialogues.count == 1)
        #expect(u(dialogues[0].text) == u("One line.\nAnother."))
    }

    @Test func doesNotMergeElementsOfDifferentKinds() {
        let kinds = parseScreenplay("JULIE\n(quietly)\nCome here.").elements.map(\.kind)
        #expect(kinds == [.character, .parenthetical, .dialogue])
    }
}

@Suite struct ParseInvariantsTests {
    @Test func keepsEveryElementOffsetWithinTheDocumentBounds() throws {
        let source = try complet()
        let length = source.utf16.count
        for e in parseScreenplay(source).elements {
            #expect(e.range.from >= 0)
            #expect(e.range.to <= length)
            #expect(e.range.from <= e.range.to)
        }
    }

    @Test func returnsElementsInNonDecreasingOrder() throws {
        let elements = parseScreenplay(try complet()).elements
        for i in 1..<elements.count {
            #expect(elements[i].range.from >= elements[i - 1].range.from)
        }
    }

    @Test func producesUniqueIdentifiers() throws {
        let s = parseScreenplay(try complet())
        #expect(Set(s.elements.map { u($0.id) }).count == s.elements.count)
        #expect(Set(s.scenes.map { u($0.id) }).count == s.scenes.count)
    }

    @Test func keepsBlockIdentifiersStableAcrossUnrelatedInsertions() {
        let original = parseScreenplay("INT. KITCHEN - DAY\n\nShe enters.")
        let edited = parseScreenplay("A note before the scene.\n\nINT. KITCHEN - DAY\n\nShe enters.")
        #expect(u(edited.scenes[0].id) == u(original.scenes[0].id))
        let a = edited.elements.first { u($0.text) == u("She enters.") }
        let b = original.elements.first { u($0.text) == u("She enters.") }
        #expect(a != nil && u(a?.id) == u(b?.id))
    }

    @Test func preservesLineBreaksInMergedInlineSpans() {
        let s = parseScreenplay("First action line.\nSecond action line.\n")
        let action = s.elements.first { $0.kind == .action }
        #expect(u(action?.text) == u("First action line.\nSecond action line."))
        #expect(u(action?.inline.map(\.text).joined()) == u("First action line.\nSecond action line."))
    }

    @Test func producesAStableSnapshotOfTheStructure() throws {
        let scenes = parseScreenplay(try complet()).scenes
        struct Row: Equatable {
            var n: [UInt16], heading: [UInt16], location: [UInt16], timeOfDay: [UInt16]?, section: [UInt16]
        }
        func row(_ n: String, _ heading: String, _ location: String, _ time: String?, _ section: String) -> Row {
            Row(n: u(n), heading: u(heading), location: u(location), timeOfDay: u(time), section: u(section))
        }
        let actual = scenes.map {
            Row(
                n: u($0.number), heading: u($0.heading), location: u($0.location), timeOfDay: u($0.timeOfDay),
                section: u($0.sectionPath.joined(separator: " > ")))
        }
        let expected = [
            row("1", "INT. CIN\u{C9}MA LE ROYAL - HALL - JOUR", "CIN\u{C9}MA LE ROYAL - HALL", "JOUR",
                "ACTE I > S\u{E9}quence 1 \u{2014} L\u{2019}annonce"),
            row("2", "INT. CIN\u{C9}MA LE ROYAL - SALLE 2 - NUIT", "CIN\u{C9}MA LE ROYAL - SALLE 2", "NUIT",
                "ACTE I > S\u{E9}quence 1 \u{2014} L\u{2019}annonce"),
            row("3", "EXT. RUE DU ROYAL - AUBE", "RUE DU ROYAL", "AUBE",
                "ACTE I > S\u{E9}quence 1 \u{2014} L\u{2019}annonce"),
            row("4", "PLUS TARD, DANS UN AUTRE MONDE", "PLUS TARD, DANS UN AUTRE MONDE", nil, "ACTE II"),
            row("5", "EXT. TOIT DU ROYAL - CR\u{C9}PUSCULE", "TOIT DU ROYAL", "CR\u{C9}PUSCULE", "ACTE II"),
            row("6", "EXT. RUE DU ROYAL - JOUR", "RUE DU ROYAL", "JOUR", "ACTE II"),
        ]
        #expect(actual == expected)
    }
}
