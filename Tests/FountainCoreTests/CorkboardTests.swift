import Foundation
import Testing

import FountainCore

// Ported from test/unit/corkboard.test.ts. Not ported: `planSceneMove(..., 1.5, 0)` returns null
// in TS because `Number.isInteger(1.5)` is false; the Swift API takes `Int`, so a fractional
// index cannot be expressed (the other refusal cases are ported).
//
// Invariant I4: every move is a list of text edits on the .fountain text; there is no stored
// scene order. The tests re-parse the edited text and ask whether it is the same screenplay in a
// different order.

private func headingsOf(_ source: String) -> [String] { parseScreenplay(source).scenes.map(\.heading) }

private func plan(_ source: String, _ from: Int, _ to: Int) -> SceneMovePlan? {
    planSceneMove(in: parseScreenplay(source), from: from, to: to)
}

private func move(_ source: String, _ from: Int, _ to: Int) -> String {
    guard let plan = plan(source, from, to) else {
        Issue.record("expected a plan")
        return source
    }
    return plan.changes.applied(to: source)!
}

private let three = ["INT. CAF\u{C9} - JOUR", "EXT. RUE - NUIT", "INT. CAVE - NUIT"]
private let simple = "\(three[0])\n\nAlix entre.\n\n\(three[1])\n\nElle court.\n\n\(three[2])\n\nLe noir.\n"

private func slice(_ s: String, _ from: Int, _ to: Int) -> String {
    String(decoding: Array(s.utf16)[from..<to], as: UTF16.self)
}

@Suite struct CorkboardTests {
    @Suite struct SceneBlockTests {
        @Test func claimsTheBlankLinesThatFollowAScene() {
            let blocks = sceneBlocks(source: simple, scenes: parseScreenplay(simple).scenes.map(\.range))
            #expect(blocks.count == 3)
            #expect(blocks[0].to == blocks[1].from)
            #expect(blocks[1].to == blocks[2].from)
            #expect(blocks[2].to == simple.utf16.count)
            #expect(slice(simple, blocks[0].from, blocks[0].to) == "INT. CAF\u{C9} - JOUR\n\nAlix entre.\n\n")
        }

        @Test func stopsBeforeASectionHeadingRatherThanCarryingItAlong() {
            let source = "INT. A - JOUR\n\nUne action.\n\n# ACTE II\n\nINT. B - JOUR\n\nUne autre.\n"
            let blocks = sceneBlocks(source: source, scenes: parseScreenplay(source).scenes.map(\.range))
            #expect(slice(source, blocks[0].from, blocks[0].to) == "INT. A - JOUR\n\nUne action.\n\n")
            #expect(slice(source, blocks[0].to, blocks[0].to + 9) == "# ACTE II")
        }

        @Test func handlesALastSceneWithNoNewlineAtTheEndOfTheFile() {
            let source = "INT. A - JOUR\n\nUne action.\n\nINT. B - JOUR\n\nLa fin."
            let blocks = sceneBlocks(source: source, scenes: parseScreenplay(source).scenes.map(\.range))
            #expect(blocks[1].to == source.utf16.count)
        }
    }

    @Suite struct MovingAScene {
        @Test func movesASceneDown() { #expect(headingsOf(move(simple, 0, 2)) == [three[1], three[2], three[0]]) }

        @Test func movesASceneUp() { #expect(headingsOf(move(simple, 2, 0)) == [three[2], three[0], three[1]]) }

        @Test func movesASceneByASinglePositionInBothDirections() {
            #expect(headingsOf(move(simple, 0, 1)) == [three[1], three[0], three[2]])
            #expect(headingsOf(move(simple, 1, 0)) == [three[1], three[0], three[2]])
        }

        @Test func carriesTheSceneBodyAlongNotJustTheHeading() {
            let moved = move(simple, 0, 2)
            #expect(moved.contains("INT. CAF\u{C9} - JOUR\n\nAlix entre."))
            #expect(moved.range(of: "Alix entre.")!.lowerBound > moved.range(of: "Le noir.")!.lowerBound)
        }

        @Test func refusesAMoveThatChangesNothing() {
            #expect(plan(simple, 1, 1) == nil)
            #expect(plan(simple, -1, 0) == nil)
            #expect(plan(simple, 0, 3) == nil)
        }

        @Test func refusesToMoveTheOnlySceneOfAScreenplay() {
            #expect(plan("INT. A - JOUR\n\nSeule.\n", 0, 0) == nil)
        }

        @Test func leavesExactlyOneBlankLineBetweenScenesWhateverTheMove() {
            for from in 0..<3 {
                for to in 0..<3 where from != to {
                    let moved = move(simple, from, to)
                    #expect(headingsOf(moved).count == 3, "\(from)->\(to)")
                    #expect(moved.range(of: "\n\n\n") == nil, "\(from)->\(to)")
                }
            }
        }

        @Test func opensABlankLineWhenTheDestinationHasOnlyASingleBreak() {
            let tight = "INT. A - JOUR\n\nAction A.\n\nINT. B - JOUR\n\nAction B.\n# ACTE II\n\nINT. C - JOUR\n\nAction C.\n"
            #expect(headingsOf(tight).count == 3)
            let after = parseScreenplay(move(tight, 0, 1)).scenes
            #expect(after.map(\.heading) == ["INT. B - JOUR", "INT. A - JOUR", "INT. C - JOUR"])
            #expect(after.map(\.sectionPath) == [[], [], ["ACTE II"]])
        }

        @Test func movesASceneIntoTheSectionItIsDroppedUnder() {
            let source = "INT. A - JOUR\n\nUne action.\n\n# ACTE II\n\nINT. B - JOUR\n\nUne autre.\n\nINT. C - JOUR\n\nLa fin.\n"
            #expect(parseScreenplay(source).scenes.map(\.sectionPath) == [[], ["ACTE II"], ["ACTE II"]])
            let moved = move(source, 0, 2)
            let after = parseScreenplay(moved).scenes
            #expect(after.map(\.heading) == ["INT. B - JOUR", "INT. C - JOUR", "INT. A - JOUR"])
            #expect(after.map(\.sectionPath) == [["ACTE II"], ["ACTE II"], ["ACTE II"]])
            #expect(moved.contains("# ACTE II"))
        }

        @Test func takesASceneOutOfASectionWhenItMovesAboveIt() {
            let source = "INT. A - JOUR\n\nUne action.\n\n# ACTE II\n\nINT. B - JOUR\n\nUne autre.\n"
            let after = parseScreenplay(move(source, 1, 0)).scenes
            #expect(after.map(\.heading) == ["INT. B - JOUR", "INT. A - JOUR"])
            #expect(after.map(\.sectionPath) == [[], []])
        }

        @Test func keepsDeclaredSceneNumbersExactlyAsTheyWere() {
            let source = "INT. A - JOUR #1# \n\nUne action.\n\nINT. B - JOUR #12# \n\nUne autre.\n\nINT. C - JOUR #A3# \n\nLa fin.\n"
            #expect(parseScreenplay(move(source, 2, 0)).scenes.map(\.number) == ["A3", "1", "12"])
        }

        @Test func carriesASynopsisWithItsScene() {
            let source = "INT. A - JOUR\n= Alix h\u{E9}site.\n\nUne action.\n\nINT. B - JOUR\n\nUne autre.\n"
            let after = parseScreenplay(move(source, 0, 1)).scenes
            #expect(after[1].heading == "INT. A - JOUR")
            #expect(after[1].synopsis == "Alix h\u{E9}site.")
            #expect(after[0].synopsis == nil)
        }

        @Test func preservesCRLFLineEndings() {
            let source = simple.replacingOccurrences(of: "\n", with: "\r\n")
            let moved = move(source, 0, 2)
            var previous: UInt8 = 0
            for byte in moved.utf8 {
                if byte == 0x0A { #expect(previous == 0x0D) }
                previous = byte
            }
            #expect(parseScreenplay(moved).scenes.map(\.heading) == [three[1], three[2], three[0]])
        }

        @Test func keepsTheTitlePageAndAnythingBeforeTheFirstSceneInPlace() {
            let source = "Title: Essai\nCredit: \u{C9}crit par\n\n\(simple)"
            let moved = move(source, 2, 0)
            #expect(moved.hasPrefix("Title: Essai\nCredit: \u{C9}crit par\n\n"))
            #expect(parseScreenplay(moved).titlePage.fields["title"] == ["Essai"])
            #expect(headingsOf(moved) == [three[2], three[0], three[1]])
        }

        @Test func addsAFinalNewlineOnlyWhenTheDocumentAlreadyHadOne() {
            let unterminated = "INT. A - JOUR\n\nUne action.\n\nINT. B - JOUR\n\nLa fin."
            let moved = move(unterminated, 0, 1)
            #expect(!moved.hasSuffix("\n"))
            #expect(headingsOf(moved) == ["INT. B - JOUR", "INT. A - JOUR"])
            #expect(move(simple, 0, 2).hasSuffix("\n"))
        }

        @Test func pointsTheCaretAtTheMovedHeading() throws {
            for (from, to) in [(0, 2), (2, 0), (1, 2), (1, 0)] {
                let plan = try #require(plan(simple, from, to))
                let moved = plan.changes.applied(to: simple)!
                let tail = String(decoding: Array(moved.utf16)[plan.caret...], as: UTF16.self)
                #expect(tail.hasPrefix(three[from]), "\(from)->\(to)")
            }
        }

        /// I4: the move is a description of text edits in the coordinates of the original text,
        /// not a stored order.
        @Test func expressesAMoveAsNonOverlappingAscendingTextEdits() throws {
            let plan = try #require(plan(simple, 0, 2))
            #expect(plan.changes.count == 2)
            #expect(plan.changes[0].range.upperBound <= plan.changes[1].range.lowerBound)
            #expect(plan.changes.applied(to: simple) != simple)
        }

        @Test func rejectsEditsThatOverlapOrLeaveTheText() {
            #expect([TextEdit(range: 0..<5, replacement: ""), TextEdit(range: 3..<4, replacement: "x")].applied(to: "abcdefgh") == nil)
            #expect([TextEdit(range: 6..<20, replacement: "")].applied(to: "abcdefgh") == nil)
        }
    }

    @Test func readsAGapPastTheDraggedCardAsOnePositionTooFar() {
        #expect(gapToTargetIndex(from: 0, gap: 2) == 1)
        #expect(gapToTargetIndex(from: 0, gap: 3) == 2)
        #expect(gapToTargetIndex(from: 1, gap: 1) == 1)
        #expect(gapToTargetIndex(from: 1, gap: 2) == 1)
        #expect(gapToTargetIndex(from: 2, gap: 0) == 0)
        #expect(gapToTargetIndex(from: 2, gap: 1) == 1)
    }

    @Suite struct EditingASynopsis {
        static let source = "INT. A - JOUR\n= Alix h\u{E9}site.\n\nUne action.\n\nINT. B - JOUR\n\nLa fin.\n"

        private func target(_ text: String, _ index: Int) -> SynopsisTarget { SynopsisTarget(parseScreenplay(text).scenes[index]) }

        @Test func insertsASynopsisUnderASceneThatHasNone() throws {
            let edit = try #require(planSynopsisEdit(source: Self.source, target: target(Self.source, 1), text: "La fille parle enfin."))
            let result = [edit].applied(to: Self.source)!
            #expect(parseScreenplay(result).scenes[1].synopsis == "La fille parle enfin.")
            #expect(result.contains("INT. B - JOUR\n= La fille parle enfin.\n\nLa fin."))
        }

        @Test func replacesAnExistingSynopsis() throws {
            let edit = try #require(planSynopsisEdit(source: Self.source, target: target(Self.source, 0), text: "Alix renonce."))
            let result = [edit].applied(to: Self.source)!
            #expect(parseScreenplay(result).scenes[0].synopsis == "Alix renonce.")
            #expect(!result.contains("h\u{E9}site"))
        }

        @Test func removesTheLineWhenTheSynopsisIsEmptied() throws {
            let edit = try #require(planSynopsisEdit(source: Self.source, target: target(Self.source, 0), text: "   "))
            let result = [edit].applied(to: Self.source)!
            #expect(parseScreenplay(result).scenes[0].synopsis == nil)
            #expect(result.hasPrefix("INT. A - JOUR\n\nUne action."))
        }

        @Test func flattensASynopsisPastedAsSeveralLines() throws {
            let edit = try #require(planSynopsisEdit(source: Self.source, target: target(Self.source, 1), text: "Elle parle.\n\nPuis se tait."))
            let scene = parseScreenplay([edit].applied(to: Self.source)!).scenes[1]
            #expect(scene.synopsis == "Elle parle. Puis se tait.")
            #expect(scene.elements.filter { $0.kind == .synopsis }.count == 1)
        }

        @Test func doesNothingWhenTheTextIsUnchangedOrEmptyOnASceneWithoutOne() {
            #expect(planSynopsisEdit(source: Self.source, target: target(Self.source, 0), text: "Alix h\u{E9}site.") == nil)
            #expect(planSynopsisEdit(source: Self.source, target: target(Self.source, 1), text: "  ") == nil)
        }

        @Test func writesWithTheDocumentLineEnding() throws {
            let crlf = Self.source.replacingOccurrences(of: "\n", with: "\r\n")
            let edit = try #require(planSynopsisEdit(source: crlf, target: target(crlf, 1), text: "Ajout\u{E9}e."))
            let result = [edit].applied(to: crlf)!
            var previous: UInt8 = 0
            for byte in result.utf8 {
                if byte == 0x0A { #expect(previous == 0x0D) }
                previous = byte
            }
            #expect(parseScreenplay(result).scenes[1].synopsis == "Ajout\u{E9}e.")
        }
    }
}
