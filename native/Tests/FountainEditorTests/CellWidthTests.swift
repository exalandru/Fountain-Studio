import AppKit
@testable import FountainEditor
import Testing

@MainActor @Suite struct CellWidthTests {
    /// Every letter and quote a French / English script uses is exactly one cell, however often and in whatever order
    /// it is measured, with a fresh provider each time.
    @Test func accentedLettersAreExactlyOneCellInEveryFreshProvider() {
        EditorFixtures.registerFonts()
        let characters = Array("éèêëàâäîïôöùûüçÉÈÀÇœŒ«»’“”…–—")
        for _ in 0..<200 {
            let provider = CellWidthProvider()
            for c in characters.shuffled() { #expect(provider.cells(c) == 1, "\(c) measured \(provider.cells(c)) cells") }
        }
    }

    /// A precomposed "é" and "e" + U+0301 are equal `Character`s but CoreText sets them differently; each keeps its own
    /// width whichever is measured first (the intermittent overprint: the NFD width leaked into every NFC "é").
    @Test func precomposedAndDecomposedAreMeasuredIndependentlyInEitherOrder() {
        EditorFixtures.registerFonts()
        let nfc: Character = "\u{E9}", nfd: Character = "e\u{301}"
        #expect(nfc == nfd)
        let fresh = CellWidthProvider()
        let nfcAlone = fresh.cells(nfc), nfdAlone = CellWidthProvider().cells(nfd)
        let decomposedFirst = CellWidthProvider()
        _ = decomposedFirst.cells(nfd)
        #expect(decomposedFirst.cells(nfc) == nfcAlone)
        #expect(nfcAlone == 1)
        let precomposedFirst = CellWidthProvider()
        _ = precomposedFirst.cells(nfc)
        #expect(precomposedFirst.cells(nfd) == nfdAlone)
    }
}
