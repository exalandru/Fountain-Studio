import Foundation
import Testing

import FountainCore

// Invariant I2: the text model never alters bytes. Open -> lex + parse -> serialise is the
// identity on bytes for LF, CRLF, BOM, NFD, no trailing newline and empty files.
//
// Swift `String ==` is canonical equivalence: "\u{E9}" == "e\u{301}" is TRUE while their bytes
// differ. Every comparison below is on UTF-8 / UTF-16 views.

@Suite struct RoundTripTests {
    @Test func swiftStringEqualityIsNotByteEquality() {
        let nfc = "\u{E9}"
        let nfd = "e\u{301}"
        #expect(nfc == nfd, "the trap this suite guards against")
        #expect(Array(nfc.utf8) != Array(nfd.utf8))
        #expect(exactlyEqual(nfc, nfd) == false)
    }

    @Test(arguments: Resources.fixtureNames) func bytesSurviveLexParseSerialise(_ fixture: String) throws {
        let bytes = try Resources.fixtureBytes(fixture)
        let text = decodeFountainText(bytes)
        #expect(Array(text.utf8) == bytes, "decoding altered the bytes")

        let doc = LexDocument(text: text)
        let screenplay = parseScreenplay(doc)

        #expect(doc.encodedBytes() == bytes, "LexDocument serialisation altered the bytes")
        #expect(Array(screenplay.source.utf8) == bytes, "Screenplay.source altered the bytes")
        #expect(Array(screenplay.source.utf16) == doc.units)
        #expect(doc.maskedText.utf16.count == doc.units.count)

        // The lexed lines tile the document: line contents + the line breaks between them
        // rebuild the exact units, and every break is "\n" or "\r\n".
        var rebuilt: [UInt16] = []
        var cursor = 0
        for line in doc.lines {
            let gap = Array(doc.units[cursor..<line.from])
            if line.line == 0 {
                #expect(gap.isEmpty)
            } else {
                #expect(gap == [0x0A] || gap == [0x0D, 0x0A], "line break \(gap) before line \(line.line)")
            }
            rebuilt += gap
            rebuilt += doc.units[line.from..<line.to]
            cursor = line.to
        }
        rebuilt += doc.units[cursor...]
        #expect(rebuilt == doc.units)
    }

    @Test func crlfIsPreservedAndNotNormalised() throws {
        let bytes = try Resources.fixtureBytes("crlf")
        #expect(bytes.contains(0x0D))
        let doc = LexDocument(text: decodeFountainText(bytes))
        #expect(doc.encodedBytes() == bytes)
        #expect(doc.units.filter { $0 == 0x0D }.count == bytes.filter { $0 == 0x0D }.count)
        #expect(doc.lines[0].to == 11, "CR excluded from the line, offsets unshifted")
        #expect(doc.lines[1].from == 13)
    }

    @Test func bomIsKeptAndReachesTheDomainAsFEFF() throws {
        let bytes = try Resources.fixtureBytes("bom")
        #expect(Array(bytes.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let text = decodeFountainText(bytes)
        #expect(text.utf16.first == 0xFEFF)
        let doc = LexDocument(text: text)
        #expect(Array(doc.encodedBytes().prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(doc.encodedBytes() == bytes)
        // The oracle sees U+FEFF too: `trim()` removes it, so the first line is still a key.
        #expect(doc.lines[0].kind == .titlePageKey)
        #expect(doc.lines[0].from == 0)
    }

    @Test func nfdIsNeitherNormalisedNorMergedWithNFC() throws {
        let bytes = try Resources.fixtureBytes("nfd")
        let text = decodeFountainText(bytes)
        #expect(bytes.contains(0xCC), "premise: the fixture holds combining marks (CC 81)")
        let nfc = text.precomposedStringWithCanonicalMapping
        #expect(nfc == text, "premise: Swift String == says they are the same text")
        #expect(Array(nfc.utf8) != bytes, "premise: the NFC form has different bytes")

        let doc = LexDocument(text: text)
        #expect(doc.encodedBytes() == bytes)
        let screenplay = parseScreenplay(doc)
        #expect(Array(screenplay.source.utf8) == bytes)
        #expect(screenplay.elements.contains { $0.text.unicodeScalars.contains("\u{301}") })
        // The unit counts are those of the NFD text (JS length), not of the NFC one.
        #expect(doc.units.count == text.utf16.count)
        #expect(doc.units.count > nfc.utf16.count)
    }

    @Test func charactersAreKeyedByCodeUnitsLikeAJSMap() {
        // "\u{C9}LODIE" (NFC) and "E\u{301}LODIE" (NFD) are two different Map keys in JS.
        let s = parseScreenplay("INT. A - DAY\n\n\u{C9}LODIE\nHi.\n\nE\u{301}LODIE\nHo.\n")
        #expect(s.characters.count == 2)
        #expect(s.characters.keys.map { Array($0.utf16) } == [Array("\u{C9}LODIE".utf16), Array("E\u{301}LODIE".utf16)])
    }

    @Test func noTrailingNewlineStaysWithoutOne() throws {
        let bytes = try Resources.fixtureBytes("no-trailing-newline")
        #expect(bytes.last != 0x0A)
        let doc = LexDocument(text: decodeFountainText(bytes))
        #expect(doc.encodedBytes() == bytes)
        #expect(doc.lines.last?.to == doc.units.count)
    }

    @Test func emptyFileRoundTrips() throws {
        let bytes = try Resources.fixtureBytes("empty")
        #expect(bytes.isEmpty)
        let doc = LexDocument(text: decodeFountainText(bytes))
        #expect(doc.encodedBytes().isEmpty)
        #expect(doc.lines.count == 1 && doc.lines[0].kind == .empty)
    }

    @Test func invalidUTF8BecomesReplacementCharactersLikeNode() {
        let text = decodeFountainText([0x41, 0xFF, 0x42])
        #expect(Array(text.utf16) == [0x41, 0xFFFD, 0x42])
    }

    /// An edit followed by its inverse restores the exact bytes, whatever the fixture.
    @Test(arguments: Resources.fixtureNames) func editThenInverseRestoresTheBytes(_ fixture: String) throws {
        let bytes = try Resources.fixtureBytes(fixture)
        var doc = LexDocument(text: decodeFountainText(bytes))
        var rng = SplitMix64(seed: 0xB17E5)
        for _ in 0..<30 {
            let edit = randomEdit(doc.units, &rng)
            let removed = Array(doc.units[edit.range])
            let inserted = Array(edit.replacement.utf16)
            let before = doc.units
            doc.apply(edit)
            let inverse = TextEdit(
                range: edit.range.lowerBound..<(edit.range.lowerBound + inserted.count),
                replacement: String(decoding: removed, as: UTF16.self))
            doc.apply(inverse)
            #expect(doc.units == before)
            #expect(differenceFromFull(doc) == nil)
        }
    }
}
