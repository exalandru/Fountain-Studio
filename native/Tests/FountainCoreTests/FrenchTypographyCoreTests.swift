import Foundation
@testable import FountainCore
import Testing

/// Print fix B in the paginator (Core): French punctuation spaces are not line-break opportunities. Print fix A: the
/// dual-dialogue `^` is not printed.
@Suite struct FrenchTypographyCoreTests {
    @Test(arguments: [
        // (text, previous, next) -> glue
        (" ", "e", "?", true), (" ", "e", "!", true), (" ", "e", ":", true), (" ", "e", ";", true), (" ", "e", "»", true),
        (" ", "«", "B", true), (" ", "e", "B", false), (" ", "e", ".", false), (" ", "e", ",", false), (" ", "e", nil, false),
        ("\u{A0}", "e", "?", false),  // a real no-break space is already one (the paginator treats it as such)
        ("\t", "e", "?", false),
    ] as [(String, String?, String?, Bool)])
    func glueTable(space: String, previous: String?, next: String?, expected: Bool) {
        let got = isFrenchGlueSpace(previous: previous?.unicodeScalars.first, space: space.unicodeScalars.first!, next: next?.unicodeScalars.first)
        #expect(got == expected)
    }

    @Test func offsetsAreUTF16() {
        #expect(frenchGlueSpaceOffsets("a ? b « c") == [1, 7])
        #expect(frenchGlueSpaceOffsets("😀 ?") == [2])
        #expect(frenchGlueSpaceOffsets("pas de marque") == [])
    }

    /// Wraps `text` as an element of `kind` and returns the lines. Dialogue is 35 columns, action 60.
    func wrap(_ text: String, dialogue: Bool = true) -> [String] {
        let source = "INT. SALLE - JOUR\n\n" + (dialogue ? "JULIE\n" + text + "\n" : text + "\n")
        let sp = parseScreenplay(source)
        guard let e = sp.elements.first(where: { $0.kind == (dialogue ? .dialogue : .action) }) else {
            Issue.record("no element for «\(text)»: \(sp.elements.map(\.kind))")
            return [text]
        }
        return wrapElement(e)
    }

    @Test(arguments: [
        // The reported case: `?` alone on the second line.
        ("Tu te souviens de la première fois ?", ["Tu te souviens de la première", "fois ?"]),
        ("Tu te souviens de la première fois !", ["Tu te souviens de la première", "fois !"]),
        ("Tu te souviens de la première fois :", ["Tu te souviens de la première", "fois :"]),
        ("Tu te souviens de la première fois ;", ["Tu te souviens de la première", "fois ;"]),
        ("Tu te souviens de la première fois »", ["Tu te souviens de la première", "fois »"]),
        // `«` is not left at the end of a line.
        ("Tu te souviens de la première fois « oui", ["Tu te souviens de la première fois", "« oui"]),
        // Without French punctuation the break is unchanged.
        ("Tu te souviens de la première fois ok", ["Tu te souviens de la première fois", "ok"]),
        ("Tu te souviens de la première fois bien", ["Tu te souviens de la première fois", "bien"]),
    ] as [(String, [String])])
    func dialogueWraps(text: String, expected: [String]) {
        #expect(wrap(text) == expected)
    }

    @Test func aLineThatFitsIsNotTouched() {
        #expect(wrap("Qui est là ?") == ["Qui est là ?"])
        #expect(wrap("Julie dit : « Je ne sais pas ; vraiment ! »", dialogue: false) == ["Julie dit : « Je ne sais pas ; vraiment ! »"])
    }

    /// No wrapped line ever starts with a mark or ends with `«`, for every length of line.
    @Test func noLineStartsWithAMarkWhateverTheLength() {
        for n in 1...70 {
            let filler = String(("abcde " as String).repeatedPrefix(n)).trimmingCharacters(in: .whitespaces)
            for tail in [" ?", " !", " :", " ;", " »", " « x", " ?!"] {
                let lines = wrap(filler + tail, dialogue: false)
                for (i, line) in lines.enumerated() where i > 0 {
                    #expect(!"?!:;»".contains(line.first!), "n=\(n) \(tail): \(lines)")
                    #expect(!lines[i - 1].hasSuffix("«"), "n=\(n) \(tail): \(lines)")
                }
            }
        }
    }

    @Test(arguments: [
        ("STEEL ^", "STEEL"), ("STEEL^", "STEEL"), ("JULIE (V.O.) ^", "JULIE (V.O.)"), ("STEEL ^  ", "STEEL"),
        ("STEEL", "STEEL"), ("^", "^"), ("A ^ B", "A ^ B"), ("MARC (CONT'D)", "MARC (CONT'D)"),
    ] as [(String, String)])
    func printedCue(line: String, expected: String) {
        #expect(printedCueText(line) == expected)
    }
}

private extension String {
    func repeatedPrefix(_ n: Int) -> String {
        var s = ""
        while s.count < n { s += self }
        return String(s.prefix(n))
    }
}
