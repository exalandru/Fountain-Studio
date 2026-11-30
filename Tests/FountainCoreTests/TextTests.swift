import Testing

import FountainCore

// Port of test/unit/text.test.ts (folding helpers used by the parser).

@Suite struct DiacriticFoldingTests {
    @Test func stripsAccentsAndRaisesTheCase() {
        #expect(u(foldDiacritics("M\u{E9}galopole")) == u("MEGALOPOLE"))
        #expect(u(foldDiacritics("\u{E9}l\u{E8}ve")) == u("ELEVE"))
        #expect(u(foldDiacritics("cr\u{EA}pe br\u{FB}l\u{E9}e")) == u("CREPE BRULEE"))
        #expect(u(foldDiacritics("")) == [])
    }

    @Test func handlesMarksAHandWrittenAccentRangeWouldMiss() {
        #expect(u(foldDiacritics("\u{110}\u{E0} N\u{1EB5}ng")) == u("\u{110}A NANG"))
        #expect(u(foldDiacritics("Ankara \u{DC}niversitesi")) == u("ANKARA UNIVERSITESI"))
    }

    @Test func leavesStruckThroughLettersAlone() {
        // Ł and Đ carry a stroke, not a combining mark: they survive folding.
        #expect(u(foldDiacritics("\u{141}\u{F3}d\u{17A}")) == u("\u{141}ODZ"))
        #expect(!foldedIncludes("\u{141}\u{F3}d\u{17A}", "lodz"))
        #expect(foldedIncludes("\u{141}\u{F3}d\u{17A}", "\u{141}odz"))
    }

    @Test func isIdempotent() {
        let once = foldDiacritics("M\u{E9}galopole - Remparts")
        #expect(u(foldDiacritics(once)) == u(once))
    }

    @Test func findsWhatAReaderMeansByAnUnaccentedQuery() {
        #expect(foldedIncludes("M\u{C9}GALOPOLE - REMPARTS", "megalopole"))
        #expect(foldedIncludes("INT. \u{C9}GLISE - NUIT", "eglise"))
        #expect(foldedIncludes("MEGALOPOLE", "m\u{E9}galopole"))
        #expect(!foldedIncludes("M\u{C9}GALOPOLE", "toit"))
    }

    @Test func treatsAnEmptyQueryAsMatchingEverything() {
        #expect(foldedIncludes("anything", ""))
        #expect(foldedIncludes("", ""))
        #expect(!foldedIncludes("", "x"))
    }

    @Test func comparesWholeNamesForEquality() {
        #expect(foldedEquals("megalopole", "M\u{C9}GALOPOLE"))
        #expect(foldedEquals("Rue", "RUE"))
        #expect(!foldedEquals("RUE", "RUE PRINCIPALE"))
    }

    /// Not in the vitest file: NFC and NFD spellings fold to the same text.
    @Test func foldsNFCAndNFDAlike() {
        #expect(u(foldDiacritics("\u{E9}")) == u(foldDiacritics("e\u{301}")))
    }
}
