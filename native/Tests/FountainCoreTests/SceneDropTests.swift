import Foundation
import Testing

import FountainCore

// Step 6: `planSceneDrop`, the Board / Timeline reorder (I4). Table of drops across acts, edge scenes,
// missing trailing blank lines, CRLF and a title page; plus a sweep of every drop on the complete fixture
// asserting the text only changes by moving one scene's block (I2: nothing else is touched).

private func headings(_ source: String) -> [String] { parseScreenplay(source).scenes.map(\.heading) }

private func drop(_ source: String, _ from: Int, _ slot: SceneDropSlot) -> String? {
    let sp = parseScreenplay(source)
    return planSceneDrop(source: sp.source, scenes: sp.scenes.map(\.range), from: from, slot: slot)?.changes.applied(to: source)
}

/// Text of every movable scene block, blank lines trimmed.
private func sceneTexts(_ source: String) -> [String] {
    let sp = parseScreenplay(source)
    let u = Array(source.utf16)
    return sceneBlocks(source: source, scenes: sp.scenes.map(\.range)).map {
        String(decoding: u[$0.from..<$0.to], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private let acts = "# ACT ONE\n\n= The start.\n\nINT. A - DAY\n\n= Note.\n\nAction A.\n\nINT. B - DAY\n\nAction B.\n\n# ACT TWO\n\nEXT. C - NIGHT\n\nAction C.\n\nEXT. D - NIGHT\n\nAction D.\n"

@Suite struct SceneDropTests {
    @Test func movesToTheEndOfAnActAndToTheStartOfTheNextOne() throws {
        // The same flat gap (between B and C), two different text positions.
        let intoTwo = try #require(drop(acts, 1, .before(2)))
        #expect(intoTwo.contains("# ACT TWO\n\nINT. B - DAY\n\nAction B.\n\nEXT. C - NIGHT"))
        #expect(headings(intoTwo) == ["INT. A - DAY", "INT. B - DAY", "EXT. C - NIGHT", "EXT. D - NIGHT"])
        let intoOne = try #require(drop(acts, 2, .after(1)))
        #expect(intoOne.contains("INT. B - DAY\n\nAction B.\n\nEXT. C - NIGHT\n\nAction C.\n\n# ACT TWO\n\nEXT. D - NIGHT"))
        #expect(!intoOne.contains("\n\n\n"))
    }

    @Test func aSynopsisAndNotesTravelWithTheirScene() throws {
        let moved = try #require(drop(acts, 0, .after(3)))
        #expect(headings(moved) == ["INT. B - DAY", "EXT. C - NIGHT", "EXT. D - NIGHT", "INT. A - DAY"])
        #expect(moved.hasSuffix("EXT. D - NIGHT\n\nAction D.\n\nINT. A - DAY\n\n= Note.\n\nAction A.\n"))
        #expect(moved.hasPrefix("# ACT ONE\n\n= The start.\n\nINT. B - DAY"))
    }

    @Test func firstAndLastSceneToTheOppositeEnds() throws {
        let simple = "INT. A - DAY\n\na\n\nINT. B - DAY\n\nb\n\nINT. C - DAY\n\nc\n"
        #expect(drop(simple, 0, .after(2)) == "INT. B - DAY\n\nb\n\nINT. C - DAY\n\nc\n\nINT. A - DAY\n\na\n")
        #expect(drop(simple, 2, .before(0)) == "INT. C - DAY\n\nc\n\nINT. A - DAY\n\na\n\nINT. B - DAY\n\nb\n\n")  // the old last block leaves its blank line behind (Electron semantics)
    }

    @Test func noTrailingBlankLineOrNewlineAtTheEnd() throws {
        let tight = "INT. A - DAY\n\na\n\nINT. B - DAY\n\nb"
        #expect(drop(tight, 0, .after(1)) == "INT. B - DAY\n\nb\n\nINT. A - DAY\n\na")
        #expect(drop(tight, 1, .before(0)) == "INT. B - DAY\n\nb\n\nINT. A - DAY\n\na\n\n")
    }

    @Test func dropsThatChangeNothingAreRefused() {
        let simple = "INT. A - DAY\n\na\n\nINT. B - DAY\n\nb\n\nINT. C - DAY\n\nc\n"
        for (from, slot) in [(1, SceneDropSlot.before(1)), (1, .after(1)), (1, .before(2)), (1, .after(0)), (0, .before(0)), (2, .after(2))] {
            #expect(drop(simple, from, slot) == nil, "\(from) \(slot)")
        }
        #expect(drop(simple, 5, .before(0)) == nil)
        #expect(drop(simple, 0, .before(9)) == nil)
        #expect(drop(simple, -1, .before(1)) == nil)
    }

    @Test func crlfStaysCrlf() throws {
        let crlf = acts.replacingOccurrences(of: "\n", with: "\r\n")
        let moved = try #require(drop(crlf, 3, .before(0)))
        #expect(headings(moved).map { $0.trimmingCharacters(in: .newlines) } == ["EXT. D - NIGHT", "INT. A - DAY", "INT. B - DAY", "EXT. C - NIGHT"])
        var previous: UInt8 = 0
        for byte in moved.utf8 {
            if byte == 0x0A { #expect(previous == 0x0D, "bare LF") }
            previous = byte
        }
        // Moved back, the document is the original again.
        let back = try #require(drop(moved, 0, .after(3)))
        #expect(back == crlf)
    }

    @Test func theTitlePageAndLeadingSectionStayPut() throws {
        let doc = "Title: Essai\nAuthor: Moi\n\n# ACT\n\nINT. A - DAY\n\na\n\nINT. B - DAY\n\nb\n"
        let moved = try #require(drop(doc, 1, .before(0)))
        #expect(moved.hasPrefix("Title: Essai\nAuthor: Moi\n\n# ACT\n\nINT. B - DAY\n\nb\n\nINT. A - DAY"))
        #expect(parseScreenplay(moved).titlePage.fields["title"] == ["Essai"])
    }

    @Test func aSceneBeforeAnyHeadingAndEmptyActs() throws {
        let doc = "INT. A - DAY\n\na\n\n# ACT TWO\n\n# ACT THREE\n\nINT. B - DAY\n\nb\n"
        let moved = try #require(drop(doc, 1, .before(0)))
        #expect(moved.hasPrefix("INT. B - DAY\n\nb\n\nINT. A - DAY\n\na\n\n# ACT TWO\n\n# ACT THREE"))
    }

    @Test func everyDropOnTheCompleteFixtureOnlyMovesOneBlock() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/complet.fountain")
        let source = decodeFountainText(Array(try Data(contentsOf: url)))
        let n = parseScreenplay(source).scenes.count
        let before = sceneTexts(source)
        func lineBag(_ s: String) -> [String] { s.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.sorted() }
        let bag = lineBag(source)
        var performed = 0
        for from in 0..<n {
            for anchor in 0..<n {
                for slot in [SceneDropSlot.before(anchor), .after(anchor)] {
                    guard let moved = drop(source, from, slot) else { continue }
                    performed += 1
                    #expect(lineBag(moved) == bag, "\(from) \(slot): lines are only reordered")
                    #expect(!moved.contains("\n\n\n"), "\(from) \(slot)")
                    let after = sceneTexts(moved)
                    #expect(after.count == n)
                    #expect(Set(after) == Set(before), "\(from) \(slot): scene blocks intact")
                }
            }
        }
        #expect(performed > n)
    }
}
