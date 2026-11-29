import Foundation
import Testing

import FountainCore

// Ported from test/unit/revision.test.ts (all 25 cases).

private func numbersOf(_ source: String) -> [String] { parseScreenplay(source).scenes.map(\.number) }

private func plan(_ source: String, _ mode: SceneNumberingMode) -> [TextEdit] {
    planSceneNumbering(source: source, scenes: parseScreenplay(source).scenes, mode: mode)
}

private func apply(_ source: String, _ edits: [TextEdit]) -> String { edits.applied(to: source)! }

@Suite struct RevisionTests {
    @Suite struct Colours {
        @Test func walksTheProductionOrderAndNeverReturnsToWhite() {
            #expect(RevisionColour.white.next == .blue)
            #expect(RevisionColour.blue.next == .pink)
            #expect(RevisionColour.cherry.next == .blue)
        }

        @Test func hasAPaperTintForEveryColourAndOnlyRecognisesRealOnes() {
            for colour in revisionColours {
                let hex = colour.paper
                #expect(hex.utf8.count == 7 && hex.hasPrefix("#"), "\(colour)")
                #expect(hex.dropFirst().allSatisfy { $0.isHexDigit && !$0.isUppercase }, "\(colour)")
                #expect(isRevisionColour(colour.rawValue))
            }
            #expect(!isRevisionColour("turquoise"))
            #expect(!isRevisionColour(nil))
            #expect(RevisionColour.white.paper == "#ffffff")
        }

        @Test func keepsEveryTintLightEnoughToReadBlackTextOn() {
            for colour in revisionColours {
                let hex = Array(colour.paper.dropFirst())
                let channels = stride(from: 0, to: 6, by: 2).map { offset -> Double in
                    let value = Double(Int(String(hex[offset...(offset + 1)]), radix: 16)!) / 255
                    return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                let luminance = 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
                #expect((luminance + 0.05) / 0.05 > 12, "\(colour)")
            }
        }
    }

    @Suite struct WhatARevisionMarks {
        static let baseline = "INT. LABO - NUIT\n\nAlice observe.\n\nALICE\nIls tiennent.\n"

        @Test func marksAChangedLineAndNothingElse() {
            let current = Self.baseline.replacingOccurrences(of: "Ils tiennent.", with: "Ils tiennent encore.")
            #expect(revisedLines(baseline: Self.baseline, current: current).sorted() == [6])
        }

        @Test func marksNothingWhenTheTextIsIdentical() {
            #expect(revisedLines(baseline: Self.baseline, current: Self.baseline).isEmpty)
        }

        @Test func marksAnInsertionOnTheLinesItAdded() {
            let current = Self.baseline.replacingOccurrences(of: "Alice observe.", with: "Alice observe.\n\nElle h\u{E9}site.")
            let marked = revisedLines(baseline: Self.baseline, current: current)
            #expect(marked.contains(5))
            #expect(!marked.contains(1))
        }

        @Test func marksTheLineADeletionClosedOnto() {
            let current = "INT. LABO - NUIT\n\nALICE\nIls tiennent.\n"
            let marked = revisedLines(baseline: Self.baseline, current: current)
            #expect(!marked.isEmpty)
            #expect(marked.min() == 3)
        }

        @Test func treatsAnEmptyBaselineAsAValidDraftBeforeAllCurrentLines() {
            #expect(!revisedLines(baseline: "", current: Self.baseline).isEmpty)
        }

        @Test func marksAWholeElementWhenOneOfItsLinesMoved() {
            let source = "INT. LABO - NUIT\n\nAlice observe.\nElle attend.\nPuis rien.\n"
            let current = source.replacingOccurrences(of: "Elle attend.", with: "Elle patiente.")
            let parsed = parseScreenplay(current)
            let revised = revisedElements(parsed.elements, lines: revisedLines(baseline: source, current: current))
            let action = parsed.elements.firstIndex { $0.kind == .action }!
            #expect(revised.contains(action))
            #expect(!revised.contains(0))
        }

        @Test func reportsNoElementWhenNothingWasMarked() {
            #expect(revisedElements(parseScreenplay(Self.baseline).elements, lines: []).isEmpty)
        }
    }

    @Suite struct AligningTheLockedDraft {
        @Test func followsALineThatTextWasInsertedAbove() {
            let alignment = alignLines(baseline: "un\ndeux\ntrois\n", current: "un\nAJOUT\nAJOUT\ndeux\ntrois\n")
            #expect(alignment[1] == 1)
            #expect(alignment[2] == 4)
            #expect(alignment[3] == 5)
        }

        @Test func pointsADeletedLineAtThePlaceItCollapsedOnto() {
            let alignment = alignLines(baseline: "un\ndeux\ntrois\n", current: "un\ntrois\n")
            #expect(alignment[1] == 1)
            #expect(alignment[2] == 2)
            #expect(alignment[3] == 2)
        }

        @Test func leavesEverythingBeforeAnAdditionWhereItWas() {
            let baseline = "un\ndeux\ntrois\n"
            let alignment = alignLines(baseline: baseline, current: baseline + String(repeating: "ajout\n", count: 200))
            #expect(alignment[1] == 1)
            #expect(alignment[3] == 3)
        }
    }

    @Suite struct LockingSceneNumbers {
        static let source = "INT. LABO - NUIT\n\nUne action.\n\nEXT. RUE - JOUR\n\nUne autre.\n\nINT. CAVE - NUIT\n\nLa fin.\n"

        @Test func numbersEveryScene() {
            let locked = apply(Self.source, plan(Self.source, .lock))
            #expect(numbersOf(locked) == ["1", "2", "3"])
            #expect(locked.contains("INT. LABO - NUIT #1#"))
        }

        @Test func replacesANumberThatWasAlreadyDeclared() {
            let numbered = "INT. A - JOUR #7#\n\nUne action.\n\nEXT. B - NUIT\n\nUne autre.\n"
            let locked = apply(numbered, plan(numbered, .lock))
            #expect(numbersOf(locked) == ["1", "2"])
            #expect(!locked.contains("#7#"))
        }

        @Test func changesNothingWhenTheNumberingIsAlreadyRight() {
            let locked = apply(Self.source, plan(Self.source, .lock))
            #expect(plan(locked, .lock).isEmpty)
        }
    }

    @Suite struct LetteringInsertedScenes {
        /// A locked screenplay, with `insert` unnumbered scenes dropped in at `after`.
        private func withInsertions(_ after: Int, _ insert: Int) -> String {
            var scenes = ["INT. UN - JOUR #1#", "EXT. DEUX - NUIT #2#", "INT. TROIS - JOUR #3#"]
            scenes.insert(contentsOf: (0..<insert).map { "EXT. NEUVE\($0) - JOUR" }, at: after)
            return scenes.map { "\($0)\n\nUne action." }.joined(separator: "\n\n") + "\n"
        }

        @Test func hangsAnInsertedSceneOffTheNumberThatFollowsIt() {
            let source = withInsertions(1, 1)
            #expect(numbersOf(apply(source, plan(source, .letters))) == ["1", "A2", "2", "3"])
        }

        @Test func lettersARunInReadingOrder() {
            let source = withInsertions(1, 3)
            #expect(numbersOf(apply(source, plan(source, .letters))) == ["1", "A2", "B2", "C2", "2", "3"])
        }

        @Test func neverTouchesANumberThatWasAlreadyDeclared() {
            let source = withInsertions(2, 1)
            let edits = plan(source, .letters)
            #expect(edits.count == 1)
            #expect(numbersOf(apply(source, edits)) == ["1", "2", "A3", "3"])
        }

        @Test func carriesOnInIntegersPastTheLastDeclaredNumber() {
            let source = withInsertions(3, 2)
            #expect(numbersOf(apply(source, plan(source, .letters))) == ["1", "2", "3", "4", "5"])
        }

        @Test func lettersASceneInsertedBeforeTheFirstOne() {
            let source = withInsertions(0, 2)
            #expect(numbersOf(apply(source, plan(source, .letters))) == ["A1", "B1", "1", "2", "3"])
        }

        @Test func skipsIAndOAndDoublesPastZ() {
            let letters = Array(sceneNumbering(parseScreenplay(withInsertions(1, 26)).scenes, mode: .letters)[1..<27])
            #expect(!letters.contains("I2"))
            #expect(!letters.contains("O2"))
            #expect(letters[7] == "H2")
            #expect(letters[8] == "J2")
            #expect(letters[23] == "Z2")
            #expect(letters[24] == "AA2")
            #expect(letters[25] == "BB2")
        }

        @Test func leavesAnUnlockedScreenplayAlone() {
            let plain = "INT. A - JOUR\n\nUne action.\n\nEXT. B - NUIT\n\nUne autre.\n"
            #expect(numbersOf(apply(plain, plan(plain, .letters))) == ["1", "2"])
        }

        @Test func keepsTheTrailingWhitespaceOfAHeadingLine() {
            let source = "INT. A - JOUR #1#  \n\nUne action.\n\nEXT. B - NUIT  \n\nUne autre.\n\nINT. C - JOUR #2#  \n\nLa fin.\n"
            let lettered = apply(source, plan(source, .letters))
            #expect(lettered.contains("EXT. B - NUIT #A2#  \n"))
            #expect(numbersOf(lettered) == ["1", "A2", "2"])
        }
    }

    @Test func pageLabelsLetterWhatOverflowsALockedPage() {
        #expect(pageLabel(base: 12, overflow: 0) == "12")
        #expect(pageLabel(base: 12, overflow: 1) == "12A")
        #expect(pageLabel(base: 12, overflow: 2) == "12B")
        #expect(pageLabel(base: 12, overflow: 8) == "12H")
        #expect(pageLabel(base: 12, overflow: 9) == "12J")
    }
}
