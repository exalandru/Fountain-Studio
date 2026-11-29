import Testing

import FountainCore

// Port of test/unit/lexer.test.ts. Same inputs, same expectations. Strings are compared by
// UTF-16 units (`u(...)`), never with `String ==`.

private func lex(_ source: String) -> [LexedLine] {
    lexDocument(masked: maskAnnotations(source).masked)
}

/// Classifies every non-empty line of a snippet.
private func kinds(_ source: String) -> [String] {
    lex(source).filter { $0.kind != .empty }.map(\.kind.rawValue)
}

@Suite struct SplitLinesTests {
    @Test func preservesOffsetsWithLF() {
        let lines = splitLines("a\nbb\n")
        #expect(lines.map { u($0.raw) } == u(["a", "bb", ""]))
        #expect(lines.map(\.from) == [0, 2, 5])
        #expect(lines.map(\.to) == [1, 4, 5])
    }

    @Test func handlesCRLFWithoutShiftingPositions() {
        let lines = splitLines("a\r\nbb")
        #expect(lines.map { u($0.raw) } == u(["a", "bb"]))
        #expect(lines[1].from == 3)
    }
}

@Suite struct SplitCharacterTests {
    @Test func plainName() {
        let p = splitCharacter("JULIE")
        #expect(u(p.name) == u("JULIE") && u(p.extensions) == [] && !p.dual)
    }

    @Test func separatesTheExtensions() {
        let p = splitCharacter("MARC (V.O.)")
        #expect(u(p.name) == u("MARC") && u(p.extensions) == u("(V.O.)") && !p.dual)
    }

    @Test func accumulatesSeveralExtensions() {
        #expect(u(splitCharacter("JULIE (CONT'D) (O.S.)").extensions) == u("(CONT'D) (O.S.)"))
    }

    @Test func detectsTheDualDialogueMarker() {
        let p = splitCharacter("MARC ^")
        #expect(u(p.name) == u("MARC") && u(p.extensions) == [] && p.dual)
    }
}

@Suite struct LexSpecificationTests {
    @Test func recognisesSceneHeadingsAndTheirPrefixes() {
        #expect(kinds("INT. KITCHEN - DAY") == ["scene_heading"])
        #expect(kinds("EXT. STREET - NIGHT") == ["scene_heading"])
        #expect(kinds("EST. CITY - DAWN") == ["scene_heading"])
        #expect(kinds("INT./EXT. CAR - DAY") == ["scene_heading"])
        #expect(kinds("I/E. CAR - DAY") == ["scene_heading"])
    }

    @Test func forcesAHeadingWithALeadingDot() {
        let lines = lex(".JULIE\u{2019}S DREAM")
        #expect(lines[0].kind == .sceneHeading)
        #expect(u(lines[0].text) == u("JULIE\u{2019}S DREAM"))
        #expect(lines[0].forced)
    }

    @Test func doesNotMistakeAnEllipsisForAForcedHeading() {
        #expect(kinds("...and then silence.") == ["action"])
    }

    @Test func extractsTheSceneNumber() {
        let lines = lex("INT. KITCHEN - DAY #1A#")
        #expect(u(lines[0].sceneNumber) == u("1A"))
        #expect(u(lines[0].text) == u("INT. KITCHEN - DAY"))
    }

    @Test func recognisesACharacterCueFollowedByDialogue() {
        #expect(kinds("INT. A - DAY\n\nJULIE\nHello.") == ["scene_heading", "character", "dialogue"])
    }

    @Test func requiresANonEmptyFollowingLineForACharacterCue() {
        // With no dialogue underneath, an upper-case line stays action.
        #expect(
            kinds("INT. A - DAY\n\nJULIE\n\nShe leaves.") == ["scene_heading", "action", "action"])
    }

    @Test func forcesACharacterWithAtEvenInLowerCase() {
        let lines = lex("@McCoy\nHello.")
        #expect(lines[0].kind == .character)
        #expect(u(lines[0].character) == u("McCoy"))
    }

    @Test func recognisesParentheticalsInsideADialogueBlock() {
        #expect(
            kinds("JULIE\n(quietly)\nCome here.") == ["character", "parenthetical", "dialogue"])
    }

    @Test func recognisesDualDialogue() {
        let lines = lex("JULIE\nYou.\n\nMARC ^\nMe.")
        let marc = lines.first { $0.character.map { u($0) == u("MARC") } ?? false }
        #expect(marc?.dual == true)
    }

    @Test func recognisesLyrics() {
        let lines = lex("~We were young")
        #expect(lines[0].kind == .lyrics)
        #expect(u(lines[0].text) == u("We were young"))
    }

    @Test func recognisesATransitionEndingInTO() {
        #expect(
            kinds("INT. A - DAY\n\nCUT TO:\n\nINT. B - DAY") == [
                "scene_heading", "transition", "scene_heading",
            ])
    }

    @Test func recognisesATransitionForcedWithGreaterThan() {
        let lines = lex("> FADE")
        #expect(lines[0].kind == .transition)
        #expect(lines[0].forced)
    }

    @Test func tellsCenteredTextApartFromATransition() {
        let lines = lex("> THE END <")
        #expect(lines[0].kind == .centered)
        #expect(u(lines[0].text) == u("THE END"))
    }

    @Test func recognisesAPageBreakWithoutMistakingItForASynopsis() {
        #expect(kinds("===") == ["page_break"])
        #expect(kinds("=====") == ["page_break"])
    }

    @Test func recognisesSectionsAndTheirDepth() {
        let sections = lex("# ACT I\n\n## Sequence 2\n\n### Beat").filter { $0.kind == .section }
        #expect(sections.map { $0.depth ?? 0 } == [1, 2, 3])
        #expect(sections.map { u($0.text) } == u(["ACT I", "Sequence 2", "Beat"]))
    }

    @Test func recognisesASynopsis() {
        let lines = lex("= Julie learns the truth.")
        #expect(lines[0].kind == .synopsis)
        #expect(u(lines[0].text) == u("Julie learns the truth."))
    }

    @Test func forcesActionWithBang() {
        let lines = lex("!INT. this is action")
        #expect(lines[0].kind == .action)
        #expect(u(lines[0].text) == u("INT. this is action"))
    }

    @Test func treatsAccentedCapitalsAsCapitals() {
        // A French character name must be recognised whatever the interface language is.
        #expect(kinds("\u{C9}LODIE\nHello.") == ["character", "dialogue"])
    }

    @Test func doesNotMistakeALineOfDigitsForACharacter() {
        #expect(kinds("1789\nA date.") == ["action", "action"])
    }

    @Test func keepsActionLinesDistinctAtTheLexerLevel() {
        // Merging into paragraphs happens in the parser, not here.
        #expect(kinds("He walks in.\nHe leaves.") == ["action", "action"])
    }
}

@Suite struct LexTitlePageTests {
    @Test func recognisesKeyValuePairsAtTheTopOfTheFile() {
        let lines = lex("Title: My Film\nAuthor: Claire\n\nINT. A - DAY")
        #expect(lines[0].kind == .titlePageKey)
        #expect(u(lines[0].key) == u("title"))
        #expect(u(lines[0].text) == u("My Film"))
        #expect(lines[3].kind == .sceneHeading)
    }

    @Test func acceptsIndentedValuesSpanningSeveralLines() {
        let lines = lex("Title:\n    _**MY FILM**_\n    Short film\n\nINT. A - DAY")
        #expect(lines.prefix(3).map(\.kind) == [.titlePageKey, .titlePageValue, .titlePageValue])
    }

    @Test func doesNotInventATitlePageWhenTheFileOpensOnAScene() {
        let lines = lex("INT. KITCHEN - DAY\n\nShe walks in.")
        #expect(lines[0].kind == .sceneHeading)
    }

    @Test func doesNotMistakeDialogueContainingAColonForATitlePage() {
        let lines = lex("INT. A - DAY\n\nJULIE\nListen: this matters.")
        #expect(lines[3].kind == .dialogue)
    }
}
