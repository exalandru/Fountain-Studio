import Foundation
import Testing

import FountainCore

// Ported from test/unit/pagination.test.ts (all 17 cases).

@Suite struct PaginationTests {

    @Suite struct LivePreview {
        @Test func usesTheScreenplayWidthAssignedToEachElementKind() throws {
            let screenplay = parseScreenplay("INT. ROOM - DAY\n\nALICE\n\(String(repeating: "word ", count: 20))\n")
            let dialogue = try #require(screenplay.elements.first { $0.kind == .dialogue })
            #expect(estimateElementLines(dialogue) > 1)
        }

        @Test func createsAdditionalPagesAfterTheBody() {
            let paragraphs = (0..<(previewLinesPerPage + 5)).map { "Action \($0 + 1)." }.joined(separator: "\n\n")
            let pages = paginatePreview(parseScreenplay(paragraphs).elements)

            #expect(pages.count == 3)
            #expect(pages[0].estimatedLines == previewLinesPerPage)
            #expect(pages[2].elementIndexes.count == 5)
        }

        @Test func honoursForcedPageBreaks() {
            let pages = paginatePreview(parseScreenplay("First action.\n\n===\n\nSecond action.\n").elements)
            #expect(pages.count == 2)
            #expect(pages[0].range.to < pages[1].range.from)
        }

        @Test func excludesSectionsAndSynopsesByDefaultButCanIncludeThem() {
            let elements = parseScreenplay("# Act one\n\n= Opening\n\nINT. ROOM - DAY\n").elements
            let hidden = paginatePreview(elements)
            let visible = paginatePreview(
                elements, options: PreviewPaginationOptions(includeSections: true, includeSynopses: true))
            #expect(hidden[0].elementIndexes.count == 1)
            #expect(visible[0].elementIndexes.count == 3)
        }
    }

    @Suite struct Production {
        private func actions(_ count: Int) -> String {
            (0..<count).map { "Action \($0)." }.joined(separator: "\n\n")
        }

        @Test func keepsASceneHeadingWithAtLeastTwoFollowingBodyLines() {
            let filler = actions(PageFormat.letter.linesPerPage - 3)
            let result = paginateScreenplay(
                parseScreenplay("\(filler)\n\nINT. ROOM - DAY\n\nOne.\nTwo.\n"),
                options: PaginationOptions(format: .letter))
            let headingPage = result.pages.firstIndex { $0.items.contains { $0.kind == .sceneHeading } }

            #expect(headingPage == 1)
            #expect(result.pages[1].items.contains { $0.text.contains("One.") })
        }

        @Test func neverLeavesACharacterCueAtTheBottomOfAPage() {
            let filler = actions(PageFormat.letter.linesPerPage - 2)
            let result = paginateScreenplay(
                parseScreenplay("\(filler)\n\nALICE\nHello there.\n"), options: PaginationOptions(format: .letter))
            let cue = result.pages.firstIndex { $0.items.contains { $0.kind == .character } }
            let dialogue = result.pages.firstIndex { $0.items.contains { $0.kind == .dialogue } }
            #expect(cue != nil)
            #expect(cue == dialogue)
        }

        @Test func keepsAParentheticalWithTheFirstLineOfDialogue() {
            let filler = actions(PageFormat.letter.linesPerPage - 4)
            let result = paginateScreenplay(
                parseScreenplay("\(filler)\n\nALICE\n(quietly)\nHello.\n"), options: PaginationOptions(format: .letter))
            let parenthetical = result.pages.firstIndex { $0.items.contains { $0.kind == .parenthetical } }
            let dialogue = result.pages.firstIndex { $0.items.contains { $0.kind == .dialogue } }
            #expect(parenthetical != nil)
            #expect(parenthetical == dialogue)
        }

        @Test func addsMoreAndAContinuedCueWhenDialogueCrossesAPage() {
            let dialogue = (0..<70).map { "spoken line \($0)" }.joined(separator: "\n")
            let result = paginateScreenplay(
                parseScreenplay("ALICE\n\(dialogue)\n"), options: PaginationOptions(format: .letter))

            #expect(result.pages.count > 1)
            #expect(result.pages[0].items.last?.kind == .more)
            #expect(result.pages[0].items.last?.text == "(MORE)")
            #expect(result.pages[1].items[0].kind == .continued)
            #expect(result.pages[1].items[0].text == "ALICE (CONT'D)")
        }

        @Test func honoursForcedBreaksWithoutAnEmptyTrailingPage() {
            let result = paginateScreenplay(
                parseScreenplay("First.\n\n===\n\nSecond.\n"), options: PaginationOptions(format: .letter))
            #expect(result.pages.count == 2)
            #expect(result.pages[0].items[0].text == "First.")
            #expect(result.pages[1].items[0].text == "Second.")
        }

        @Test func fitsMoreLinesOnA4ThanLetter() {
            let screenplay = parseScreenplay(
                (0..<(PageFormat.a4.linesPerPage / 2)).map { "Action \($0)." }.joined(separator: "\n\n"))
            #expect(paginateScreenplay(screenplay, options: PaginationOptions(format: .a4)).pages.count == 1)
            #expect(paginateScreenplay(screenplay, options: PaginationOptions(format: .letter)).pages.count > 1)
        }
    }

    /// Page numbers as the reader of the issued set reads them: by the label on the page.
    @Suite struct LockedPages {
        private func blocks(_ count: Int) -> String {
            (0..<count).map { "Action \($0)." }.joined(separator: "\n\n")
        }

        /// 1-based source line of the block whose text is `text`.
        private func lineOf(_ source: String, _ text: String) -> Int {
            let range = source.range(of: text)!
            return source[source.startIndex..<range.lowerBound].filter { $0 == "\n" }.count + 1
        }

        private func paginate(_ source: String, _ starts: [Int]) -> PaginationResult {
            paginateScreenplay(
                parseScreenplay(source), options: PaginationOptions(format: .letter, lockedPageStarts: starts))
        }

        @Test func labelsPagesByPositionWhenNothingIsLocked() {
            let result = paginateScreenplay(parseScreenplay(blocks(120)), options: PaginationOptions(format: .letter))
            #expect(result.pages.count > 2)
            #expect(result.pages.map(\.number) == result.pages.map { String($0.index + 1) })
            #expect(result.pages.allSatisfy { $0.lockIndex == nil })
        }

        @Test func opensAPageExactlyWhereALockedStartSays() {
            let source = blocks(30)
            let result = paginate(source, [1, lineOf(source, "Action 10.")])
            #expect(result.pages.count == 2)
            #expect(result.pages[1].items[0].text == "Action 10.")
            #expect(result.pages.map(\.number) == ["1", "2"])
        }

        @Test func sendsOverflowOntoALetteredPageLeavingTheNextNumberAlone() {
            let source = blocks(60)
            let result = paginate(source, [1, lineOf(source, "Action 40.")])
            #expect(result.pages.map(\.number) == ["1", "1A", "2"])
            let second = result.pages.first { $0.number == "2" }
            #expect(second?.items[0].text == "Action 40.")
        }

        @Test func leavesAPageShortRatherThanPullingTheNextPageBack() {
            let source = blocks(90)
            let result = paginate(source, [1, lineOf(source, "Action 4."), lineOf(source, "Action 60.")])
            #expect(result.pages[0].usedLines < PageFormat.letter.linesPerPage / 2)
            #expect(result.pages[1].number == "2")
        }

        @Test func numbersPagesAddedPastTheLastLockedOneInPlainIntegers() {
            let source = blocks(120)
            let result = paginate(source, [1, lineOf(source, "Action 25.")])
            let labels = result.pages.map(\.number)
            #expect(Array(labels.prefix(2)) == ["1", "2"])
            let rest = Array(labels.dropFirst(2))
            #expect(rest == rest.indices.map { String($0 + 3) })
        }

        @Test func ignoresALockedStartPastTheEndOfTheScreenplay() {
            let result = paginate(blocks(10), [1, 9_000])
            #expect(result.pages.count == 1)
            #expect(result.pages[0].number == "1")
        }

        @Test func dropsTheLaterOfTwoStartsThatLandOnTheSameElement() {
            let source = blocks(30)
            let line = lineOf(source, "Action 10.")
            let result = paginate(source, [1, line, line])
            #expect(result.pages.map(\.number) == ["1", "2"])
            #expect(result.pages.allSatisfy { !$0.items.isEmpty })
        }
    }

    /// Pagination runs on a document that was already parsed: the entry point takes the parsed
    /// elements and scenes, and gives the same result as the screenplay overload.
    @Test func paginatesFromAParsedDocumentWithoutReparsing() {
        let screenplay = parseScreenplay("INT. A - DAY\n\nAction.\n\nBOB\nHello.\n")
        let direct = paginateScreenplay(screenplay)
        let parts = paginateScreenplay(elements: screenplay.elements, scenes: screenplay.scenes)
        #expect(serialize(json(direct)).utf16.elementsEqual(serialize(json(parts)).utf16))
        #expect(direct.scenePages == [0])
    }
}
