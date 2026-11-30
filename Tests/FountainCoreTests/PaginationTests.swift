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

/// Q-lyrics, fixed by the owner on 2026-11-29 (intentional divergence from the frozen TS).
/// The TS gave lyrics no leading blank line (`['dialogue','parenthetical','lyrics']`, pagination
/// index.ts:68 and :389). The rule now: dialogue and parentheticals have none, EVERY other element
/// (lyrics included) has one blank line before it unless it opens a page.
@Suite struct LyricsLeadingLineTests {
    @Test func aLyricsBlockGetsItsLeadingLine() {
        let screenplay = parseScreenplay("INT. ROOM - DAY\n\nAction.\n\n~Sing it\n~and again\n\nMore action.\n")
        let lyrics = screenplay.elements.first { $0.kind == .lyrics }
        #expect(lyrics != nil)
        guard let lyrics else { return }
        // 2 wrapped lines + 1 leading line (the TS said 2).
        #expect(estimateElementLines(lyrics) == 3)
        let result = paginateScreenplay(screenplay, options: PaginationOptions(format: .letter))
        let item = result.pages[0].items.first { $0.kind == .lyrics }
        #expect(item?.leadingLines == 1)
        // heading 1, action 1+1, lyrics 1+2, action 1+1
        #expect(result.pages[0].usedLines == 1 + 2 + 3 + 2)
    }

    @Test func dialogueAndParentheticalsStillHaveNone() {
        let screenplay = parseScreenplay("JULIE\n(softly)\nHello.\n")
        let result = paginateScreenplay(screenplay, options: PaginationOptions(format: .letter))
        for item in result.pages[0].items where item.kind == .parenthetical || item.kind == .dialogue {
            #expect(item.leadingLines == 0)
        }
    }

    @Test func lyricsOpeningAPageHaveNoLeadingLine() {
        let result = paginateScreenplay(parseScreenplay("~Sing it\n"), options: PaginationOptions(format: .letter))
        #expect(result.pages[0].items.first?.leadingLines == 0)
        #expect(result.pages[0].usedLines == 1)
    }

    @Test func theExclusionListIsExactlyTheGoldensThatDiffer() {
        let names = DerivedParityTests.exclusions.map { "\($0.fixture).\($0.module): \($0.reason)" }.sorted()
        #expect(names == [
            "complet.pagination: Q-lyrics fixed by owner 2026-11-29",
            "complet.stats: Q-lyrics fixed by owner 2026-11-29",
            "pagination-edge.pagination: Q-lyrics fixed by owner 2026-11-29",
            "pagination-edge.pagination: Q-width60 fixed by owner 2026-11-29",
            "pagination-edge.pagination: Q-wrap-typesetter fixed 2026-11-29",
            "pagination-edge.stats: Q-width60 fixed by owner 2026-11-29",
            "pagination-edge.stats: Q-wrap-typesetter fixed 2026-11-29",
            "quirks-body.pagination: Q-lyrics fixed by owner 2026-11-29",
            "quirks-body.stats: Q-lyrics fixed by owner 2026-11-29",
        ])
    }
}

/// Q-width60, fixed by the owner on 2026-11-29 (D17; intentional divergence from the frozen TS,
/// which wrapped these at 61). Action, scene headings, centered text, sections and synopses print
/// 60 characters wide (6 in at 10 characters per inch); the other widths are unchanged.
@Suite struct PrintWidthTests {
    /// A line of exactly `n` characters made of words, so that it wraps at a space.
    private func line(_ n: Int) -> String {
        var s = String(String(repeating: "abcd ", count: n / 5 + 2).prefix(n))
        if s.hasSuffix(" ") { s = String(s.dropLast()) + "x" }
        return s
    }

    private func element(_ kind: ElementKind, _ source: String) -> Element? {
        parseScreenplay(source).elements.first { $0.kind == kind }
    }

    /// (kind, source of a script whose element carries a `printed`-character line)
    private func source(_ kind: ElementKind, printed n: Int) -> String {
        switch kind {
        case .action: return "INT. ROOM - DAY\n\n" + line(n) + "\n"
        case .sceneHeading: return "INT. " + line(n - 5) + "\n"
        case .centered: return ">" + line(n) + "<\n"
        case .section: return "# " + line(n) + "\n"
        default: return "= " + line(n) + "\n"  // synopsis
        }
    }

    @Test(arguments: [ElementKind.action, .sceneHeading, .centered, .section, .synopsis])
    func aSixtyCharacterLineFitsAndASixtyOneCharacterLineWraps(_ kind: ElementKind) throws {
        let fits = try #require(element(kind, source(kind, printed: 60)), "\(kind) at 60")
        let wraps = try #require(element(kind, source(kind, printed: 61)), "\(kind) at 61")
        #expect(wrapElement(fits).count == 1, "\(kind): 60 characters on one line")
        #expect(wrapElement(wraps).count == 2, "\(kind): 61 characters wrap (the TS kept them on one line)")
        #expect(estimateElementLines(wraps) == estimateElementLines(fits) + 1)
    }

    @Test func otherWidthsAreUnchanged() throws {
        // (source, kind, width): a line of `width` characters fits, one more wraps.
        let cases: [(String, ElementKind, Int)] = [
            ("@", .character, 38), ("JULIE\n", .dialogue, 35), ("JULIE\n(", .parenthetical, 26), (">", .transition, 16),
        ]
        for (prefix, kind, width) in cases {
            func wrapped(_ n: Int) throws -> Int {
                var text = prefix + line(n)
                if kind == .parenthetical { text += ")" }
                let all = parseScreenplay(text + "\n").elements
                let element = try #require(all.first { $0.kind == kind }, "\(kind) at \(n)")
                return wrapElement(element).count
            }
            // The parenthetical's own brackets count toward its width.
            let adjust = kind == .parenthetical ? 2 : 0
            #expect(try wrapped(width - adjust) == 1, "\(kind) at \(width)")
            #expect(try wrapped(width + 1 - adjust) == 2, "\(kind) at \(width + 1)")
        }
    }

    @Test func aSixtyOneCharacterActionLineTakesTwoPrintedLinesOnThePage() {
        let result = paginateScreenplay(parseScreenplay(source(.action, printed: 61)), options: PaginationOptions(format: .letter))
        let item = result.pages[0].items.first { $0.kind == .action }
        #expect(item?.lines.count == 2)
    }
}

/// Q-wrap-typesetter, decision D18 (2026-11-29): the paginator wraps the way the typesetter that
/// draws and prints the text does. Widths are cells per grapheme (default 1, a function can say
/// otherwise), a line breaks at the last white space that fits (or between ideographs and emoji),
/// trailing white space hangs, a word longer than a line is cut by grapheme. The frozen TS cut
/// mid-word when the last space lay in the first 45 % of the line and counted code points.
@Suite struct TypesetterWrapTests {
    private func wrap(_ line: String, cells: CellWidth? = nil) throws -> [String] {
        let screenplay = parseScreenplay("INT. ROOM - DAY\n\n" + line + "\n")
        let element = try #require(screenplay.elements.first { $0.kind == .action })
        return wrapElement(element, cellWidth: cells)
    }

    @Test func aShortWordBeforeALongWordBreaksAtTheSpace() throws {
        let long = String(repeating: "x", count: 70)
        // The TS (boundary 1 < 45 % of 60) kept "a " + 58 x on the first line.
        #expect(try wrap("a " + long) == ["a", String(repeating: "x", count: 60), String(repeating: "x", count: 10)])
    }

    @Test func aWordThatFitsMovesToTheNextLineAndTrailingSpacesHang() throws {
        let sixty = String(repeating: "a", count: 60)
        #expect(try wrap(sixty).count == 1)
        #expect(try wrap(sixty + " word") == [sixty, "word"])  // the space after 60 cells hangs
        #expect(try wrap(sixty + "   word") == [sixty, "word"])
        #expect(try wrap(String(repeating: "a", count: 61)).count == 2)
        // The last space that fits, even in the first half of the line (the TS cut at 60 here).
        let text = "ab " + String(repeating: "c", count: 55) + " dd"  // 3 + 55 = 58, " dd" would make 61
        #expect(try wrap(text) == ["ab " + String(repeating: "c", count: 55), "dd"])
    }

    @Test func aLongWordIsCutByGraphemeNeverInsideOne() throws {
        let accented = String(repeating: "e\u{301}", count: 70)  // 70 graphemes, 140 scalars
        let lines = try wrap(accented)
        #expect(lines.map { $0.count } == [60, 10])
        #expect(lines.joined() == accented)
        let family = String(repeating: "👨‍👩‍👧", count: 65)  // one grapheme each
        #expect(try wrap(family).map { $0.count } == [60, 5])
    }

    @Test func wideGlyphsTakeTheirCells() throws {
        let wide: CellWidth = { $0 == "😀" ? 2 : 1 }
        let emoji = String(repeating: "😀", count: 40)  // 80 cells
        #expect(try wrap(emoji, cells: wide).map { $0.count } == [30, 10])
        #expect(try wrap(emoji).map { $0.count } == [40])  // default: one cell per grapheme
        // Fractional advances: 59.96 cells fit, 60.1 do not.
        let frac: CellWidth = { $0 == "w" ? 2.5 : 1 }
        #expect(try wrap(String(repeating: "w", count: 24), cells: frac).count == 1)  // 60.0
        #expect(try wrap(String(repeating: "w", count: 25), cells: frac).count == 2)  // 62.5
    }

    @Test func breaksBetweenIdeographsAndEmojiButNotInsideLatinWords() throws {
        let cjk = String(repeating: "日", count: 100)
        #expect(try wrap(cjk).map { $0.count } == [60, 40])
        // "abc " then ideographs: the line is filled with ideographs, it does not break at the space.
        let mixed = "abc " + String(repeating: "日", count: 70)
        #expect(try wrap(mixed).map { $0.count } == [60, 14])
        // Emoji after a space: the same.
        let emoji = "ab " + String(repeating: "😀", count: 70)
        #expect(try wrap(emoji).map { $0.count } == [60, 13])
    }

    @Test func theDefaultCountsGraphemesNotScalars() throws {
        #expect(try wrap(String(repeating: "e\u{301}", count: 60)).count == 1)  // 120 scalars, 60 graphemes
        #expect(try wrap(String(repeating: "e\u{301}", count: 61)).count == 2)
    }
}
