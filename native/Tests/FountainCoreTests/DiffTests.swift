import Foundation
import Testing

import FountainCore

// Ported from test/unit/diff.test.ts (all 18 cases).

@Suite struct DiffTests {
    private static func render(_ before: String, _ after: String) -> [String] {
        diffLines(before, after).lines.map { line in
            let mark = line.kind == .added ? "+" : line.kind == .removed ? "-" : " "
            return mark + line.text
        }
    }

    @Suite struct LineDiffTests {
        @Test func reportsNoChangeBetweenIdenticalTexts() {
            let result = diffLines("a\nb\nc", "a\nb\nc")
            #expect(result.added == 0)
            #expect(result.removed == 0)
            #expect(!result.coarse)
            #expect(result.lines.allSatisfy { $0.kind == .equal })
        }

        @Test func numbersLinesOnTheSideTheyComeFrom() {
            let result = diffLines("a\nb\nd", "a\nc\nd")
            let shape = result.lines.map { [$0.kind.rawValue, $0.text, $0.beforeLine.map(String.init) ?? "-", $0.afterLine.map(String.init) ?? "-"] }
            #expect(
                shape == [
                    ["equal", "a", "1", "1"], ["removed", "b", "2", "-"], ["added", "c", "-", "2"],
                    ["equal", "d", "3", "3"],
                ])
            #expect(result.added == 1)
            #expect(result.removed == 1)
        }

        @Test func handlesAPureInsertion() {
            #expect(DiffTests.render("a\nc", "a\nb\nc") == [" a", "+b", " c"])
        }

        @Test func handlesAPureDeletion() {
            #expect(DiffTests.render("a\nb\nc", "a\nc") == [" a", "-b", " c"])
        }

        @Test func handlesAnEmptySideInEachDirection() {
            let insertion = diffLines("", "a\nb")
            #expect(insertion.added == 2 && insertion.removed == 0)
            let deletion = diffLines("a\nb", "")
            #expect(deletion.added == 0 && deletion.removed == 2)
            let nothing = diffLines("", "")
            #expect(nothing.added == 0 && nothing.removed == 0)
        }

        @Test func treatsCRLFAndLFAsTheSameLineBreak() {
            let result = diffLines("a\r\nb", "a\nb")
            #expect(result.added == 0 && result.removed == 0)
        }

        @Test func trimsTheCommonPrefixAndSuffixRatherThanAligningTheWholeDocument() {
            let head = (0..<2_000).map { "head \($0)" }
            let tail = (0..<2_000).map { "tail \($0)" }
            let result = diffLines(
                (head + ["MIDDLE BEFORE"] + tail).joined(separator: "\n"),
                (head + ["MIDDLE AFTER"] + tail).joined(separator: "\n"))
            #expect(result.added == 1 && result.removed == 1 && !result.coarse)
            #expect(result.lines.count == 4_002)
        }

        @Test func anchorsOnUniqueCommonLinesWhenTheRegionExceedsTheAlignmentBudget() {
            func block(_ label: String, _ size: Int) -> [String] { (0..<size).map { "\(label) line \($0)" } }
            let before = (block("alpha", 1_200) + ["INT. UNIQUE ANCHOR - NIGHT"] + block("beta", 1_200)).joined(separator: "\n")
            let after = (block("gamma", 1_200) + ["INT. UNIQUE ANCHOR - NIGHT"] + block("delta", 1_200)).joined(separator: "\n")
            let result = diffLines(before, after)
            #expect(!result.coarse)
            #expect(result.lines.contains { $0.kind == .equal && $0.text.contains("ANCHOR") })
            #expect(result.added == 2_400 && result.removed == 2_400)
        }

        @Test func fallsBackToAWholesaleReplacementAndSaysSoWhenNothingCanBeAnchored() {
            let before = (0..<2_400).map { "before \($0 % 1_200)" }.joined(separator: "\n")
            let after = (0..<2_400).map { "after \($0 % 1_200)" }.joined(separator: "\n")
            let result = diffLines(before, after)
            #expect(result.coarse)
            #expect(result.added == 2_400 && result.removed == 2_400)
            #expect(result.lines.count == 4_800)
        }

        /// Swift `==` would call these two lines equal; the diff compares code units.
        @Test func comparesLinesByCodeUnitsNotByCanonicalEquivalence() {
            let result = diffLines("caf\u{E9}", "cafe\u{301}")
            #expect(result.added == 1 && result.removed == 1)
        }
    }

    @Suite struct HunkTests {
        @Test func returnsNothingWhenThereIsNoChange() {
            #expect(collapseToHunks(diffLines("a\nb\nc", "a\nb\nc").lines).isEmpty)
        }

        @Test func keepsOnlyTheChangeAndItsContextAndCountsWhatItSkipped() {
            let before = (0..<40).map { "line \($0)" }.joined(separator: "\n")
            let after = before.replacingOccurrences(of: "line 20", with: "line 20 rewritten")
            let hunks = collapseToHunks(diffLines(before, after).lines, context: 2)
            #expect(hunks.count == 1)
            #expect(hunks[0].lines.count == 6)
            #expect(hunks[0].skippedBefore == 18)
            #expect(hunks[0].lines.map(\.kind) == [.equal, .equal, .removed, .added, .equal, .equal])
        }

        @Test func splitsDistantChangesIntoSeparateHunks() {
            let before = (0..<60).map { "line \($0)" }.joined(separator: "\n")
            let after = before.replacingOccurrences(of: "line 5", with: "five")
                .replacingOccurrences(of: "line 50", with: "fifty")
            let hunks = collapseToHunks(diffLines(before, after).lines, context: 2)
            #expect(hunks.count == 2)
            #expect(hunks[1].skippedBefore > 0)
        }
    }

    @Suite struct SceneDiffTests {
        static let screenplay =
            "INT. LABO - NUIT\n\nAlice observe les serveurs.\n\nEXT. RUE - JOUR\n\nElle court.\n\nINT. BUREAU - SOIR\n\nBoris attend.\n"

        private func shape(_ changes: [SceneChange]) -> [String] {
            changes.map {
                "\($0.kind.rawValue)|\($0.number)|\($0.heading)|\($0.beforeIndex.map(String.init) ?? "-")|\($0.afterIndex.map(String.init) ?? "-")"
            }
        }

        private func changes(_ after: String) -> [SceneChange] {
            diffScenes(before: parseScreenplay(Self.screenplay), after: parseScreenplay(after))
        }

        @Test func reportsNothingWhenTheDocumentIsUnchanged() {
            #expect(changes(Self.screenplay).isEmpty)
        }

        @Test func reportsARewrittenBodyAsModifiedKeepingTheSceneIdentity() {
            let after = Self.screenplay.replacingOccurrences(of: "Elle court.", with: "Elle ralentit, puis s\u{2019}arr\u{EA}te.")
            #expect(shape(changes(after)) == ["modified|2|EXT. RUE - JOUR|2|2"])
        }

        @Test func reportsAnInsertedSceneAsAddedWithoutDisturbingItsNeighbours() {
            let after = Self.screenplay.replacingOccurrences(
                of: "INT. BUREAU - SOIR", with: "EXT. TOIT - AUBE\n\nElle respire.\n\nINT. BUREAU - SOIR")
            #expect(shape(changes(after)) == ["added|3|EXT. TOIT - AUBE|-|3", "moved|4|INT. BUREAU - SOIR|3|4"])
        }

        @Test func reportsADeletedSceneAsRemoved() {
            let after = Self.screenplay.replacingOccurrences(of: "EXT. RUE - JOUR\n\nElle court.\n\n", with: "")
            #expect(shape(changes(after)) == ["moved|2|INT. BUREAU - SOIR|3|2", "removed|2|EXT. RUE - JOUR|2|-"])
        }

        @Test func reportsAReorderedSceneAsMovedRatherThanADeletionAndAnAddition() {
            let after = "INT. BUREAU - SOIR\n\nBoris attend.\n\nINT. LABO - NUIT\n\nAlice observe les serveurs.\n\nEXT. RUE - JOUR\n\nElle court.\n"
            let result = changes(after)
            #expect(result.allSatisfy { $0.kind == .moved })
            #expect(shape(result).contains("moved|1|INT. BUREAU - SOIR|3|1"))
        }

        @Test func readsARetitledSceneAsARemovalAndAnAddition() {
            let after = Self.screenplay.replacingOccurrences(of: "EXT. RUE - JOUR", with: "EXT. RUELLE - JOUR")
            let result = changes(after)
            #expect(result.map { "\($0.kind.rawValue)|\($0.heading)" } == ["added|EXT. RUELLE - JOUR", "removed|EXT. RUE - JOUR"])
        }
    }
}
