import Testing

import FountainCore

// Port of test/unit/inline.test.ts.

/// `[text, styles]` with styles in {b, i, u}.
private func shape(_ text: String) -> [[UInt16]] {
    parseInline(text).map { span in
        var styles = ""
        if span.bold { styles += "b" }
        if span.italic { styles += "i" }
        if span.underline { styles += "u" }
        return u(span.text) + [0xFFFF] + u(styles)
    }
}

/// Expected shape from `(text, styles)` pairs.
private func shapes(_ pairs: [(String, String)]) -> [[UInt16]] {
    pairs.map { u($0.0) + [0xFFFF] + u($0.1) }
}

@Suite struct ParseInlineTests {
    @Test func leavesPlainTextUntouched() {
        #expect(shape("Julie walks in.") == shapes([("Julie walks in.", "")]))
    }

    @Test func recognisesItalics() {
        #expect(
            shape("She is *in a hurry*.")
                == shapes([("She is ", ""), ("in a hurry", "i"), (".", "")]))
    }

    @Test func recognisesBold() {
        #expect(shape("**CAREFUL**") == shapes([("CAREFUL", "b")]))
    }

    @Test func recognisesBoldItalicsWithThreeAsterisks() {
        #expect(shape("***really***") == shapes([("really", "bi")]))
    }

    @Test func recognisesUnderline() {
        #expect(shape("_important_") == shapes([("important", "u")]))
    }

    @Test func combinesNestedUnderlineAndBold() {
        #expect(shape("_**both at once**_") == shapes([("both at once", "bu")]))
    }

    @Test func doesNotStartEmphasisWhenTheDelimiterIsFollowedByASpace() {
        #expect(shape("2 * 3 * 4") == shapes([("2 * 3 * 4", "")]))
    }

    @Test func handlesAnEscapedLiteralAsterisk() {
        #expect(shape("Note\\*") == shapes([("Note*", "")]))
    }

    @Test func leavesAnUnpairedAsteriskAsIs() {
        #expect(shape("5 * 3 = 15") == shapes([("5 * 3 = 15", "")]))
    }

    @Test func keepsAbsoluteOffsetsExact() {
        let spans = parseInline("ab *cd* ef", offset: 100)
        #expect(spans.map { u($0.text) } == u(["ab ", "cd", " ef"]))
        #expect(spans.map(\.from) == [100, 104, 107])
        #expect(spans.map(\.to) == [103, 106, 110])
    }

    @Test func stripEmphasisRemovesTheMarkers() {
        #expect(
            u(stripEmphasis("One **word** and *another*")) == u("One word and another"))
    }

    @Test func handlesSeveralEmphasesOnTheSameLine() {
        #expect(shape("*a* and *b*") == shapes([("a", "i"), (" and ", ""), ("b", "i")]))
    }

    @Test func exposesExactMarkerRangesForTheFormattedEditorMode() {
        #expect(
            inlineMarkerRanges("A **bold** and _line_", offset: 10) == [
                SourceRange(from: 12, to: 14), SourceRange(from: 18, to: 20),
                SourceRange(from: 25, to: 26), SourceRange(from: 30, to: 31),
            ])
    }

    @Test func resolvesEmphasisInsideAccentedFrenchText() {
        // The parser works on UTF-16 code units; accents must not shift offsets.
        #expect(
            shape("\u{C9}lodie s\u{2019}*\u{E9}loigne*")
                == shapes([("\u{C9}lodie s\u{2019}", ""), ("\u{E9}loigne", "i")]))
    }

    /// Beyond the vitest cases: astral characters count as two units, and the NFD form keeps
    /// its combining mark inside the span (offsets are unit offsets).
    @Test func astralAndCombiningCharactersKeepUnitOffsets() {
        let spans = parseInline("\u{1F600} *e\u{301}*", offset: 0)
        #expect(spans.map(\.from) == [0, 4])
        #expect(spans.map(\.to) == [3, 6])
        #expect(u(spans[1].text) == u("e\u{301}"))
    }
}
