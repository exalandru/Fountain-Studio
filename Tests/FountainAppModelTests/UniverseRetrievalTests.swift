import FountainCore
import Foundation
import Testing

@testable import FountainAppModel

/// Plan step 7, D-D: which scenes of the project answer a question (lexical + entities, no dependency).
@Suite struct UniverseRetrievalTests {
    static let signal = UniverseScriptText(path: "The Last Signal.fountain", name: "The Last Signal", text: """
        INT. RADIO REPAIR SHOP - NIGHT

        Shelves of dead radios with paper tags. One of them hums.

        MARA
        The light. It's counting.

        EXT. ROOFTOP - SUNSET

        ADA
        Two long, three short. Only at sunset.
        """)
    static let episode = UniverseScriptText(path: "Spin-off/Static.fountain", name: "Static", text: """
        INT. KITCHEN - DAY

        Jonas pours coffee. A marathon plays on the radio.

        EXT. CITY STREET - DAWN

        Mara films the streetlights. The pattern is back.

        MARA
        Day nine.
        """)
    static let scripts = [signal, episode]

    static func sheet(_ name: String, aliases: [String] = []) -> BibleEntry {
        BibleEntry(id: "id-" + name, kind: .character, name: name, aliases: aliases)
    }

    static func rank(_ question: String, _ scripts: [UniverseScriptText] = scripts, bible: [BibleEntry] = [], budget: Int = maxBibleContextCharacters) -> [UniverseRetrieval.Passage] {
        var file = BibleFile()
        file.entries = bible
        return UniverseRetrieval.rank(question: question, scripts: scripts, bible: file, budget: budget)
    }

    static func headings(_ passages: [UniverseRetrieval.Passage]) -> [String] { passages.map { $0.scene.scriptName + " · " + $0.scene.heading } }

    @Test func aWordFindsTheScenesThatHoldItAcrossScripts() {
        let found = Self.headings(Self.rank("who hears the pattern"))
        #expect(found == ["Static · EXT. CITY STREET - DAWN"])
        let hums = Self.headings(Self.rank("what hums"))
        #expect(hums == ["The Last Signal · INT. RADIO REPAIR SHOP - NIGHT"])
    }

    @Test func aSheetNamedInTheQuestionBoostsItsScenesInEveryScript() {
        // "Ada" appears only in the first script; MARA in both. The sheet's name in the question lifts all its scenes.
        let without = Self.rank("where is the sunset")
        #expect(Self.headings(without) == ["The Last Signal · EXT. ROOFTOP - SUNSET"])
        let withMara = Self.rank("where is Mara at the sunset", bible: [Self.sheet("MARA")])
        let order = Self.headings(withMara)
        #expect(Set(order) == [
            "The Last Signal · INT. RADIO REPAIR SHOP - NIGHT", "Static · EXT. CITY STREET - DAWN", "The Last Signal · EXT. ROOFTOP - SUNSET",
        ])
        // The boost is fixed, once per sheet, on the scenes that name it (MARA is in two of the three) and on no other.
        let plain = Self.rank("where is Mara at the sunset")
        let boosted = Dictionary(uniqueKeysWithValues: withMara.map { ($0.id, $0.score) })
        for p in plain {
            let names = UniverseRetrieval.contains(UniverseRetrieval.words(p.scene.text), ["MARA"])
            #expect(abs((boosted[p.id] ?? 0) - p.score - (names ? UniverseRetrieval.entityBoost : 0)) < 0.000_001, "\(p.id)")
        }
    }

    @Test func anAliasInTheQuestionBoostsToo() {
        let found = Self.rank("what does Mara Vell say", bible: [Self.sheet("MARA", aliases: ["Mara Vell"])])
        #expect(Self.headings(found).contains("The Last Signal · INT. RADIO REPAIR SHOP - NIGHT"))
        // A sheet that the question does not name changes nothing.
        let other = Self.rank("what hums", bible: [Self.sheet("ADA")])
        #expect(other.map(\.score) == Self.rank("what hums").map(\.score))
    }

    @Test func accentsAndCaseAreFolded() {
        let script = UniverseScriptText(path: "a.fountain", name: "a", text: "INT. CAFÉ - JOUR\n\nÉLODIE\nLe pâté est prêt.\n")
        #expect(Self.rank("ELODIE", [script]).count == 1)
        #expect(Self.rank("cafe", [script]).count == 1)
        #expect(Self.rank("PATE", [script]).count == 1)
    }

    @Test func aWordInsideAnotherWordDoesNotMatch() {
        // "marathon" is in the second script; "mara" is a name, not a prefix of it.
        let found = Self.rank("mara", [Self.episode.withText("INT. KITCHEN - DAY\n\nA marathon plays on the radio.\n")])
        #expect(found.isEmpty)
        let sheet = Self.rank("Where is Mara", [Self.episode.withText("INT. KITCHEN - DAY\n\nA marathon plays on the radio.\n")], bible: [Self.sheet("MARA")])
        #expect(sheet.isEmpty, "a sheet's name inside another word is not a mention")
        #expect(UniverseRetrieval.contains(["A", "MARATHON"], ["MARA"]) == false)
    }

    @Test func stopWordsOfEnglishAndFrenchDoNotCount() {
        #expect(UniverseRetrieval.terms(of: "Who has heard the pattern, and what did they hear?") == ["HEARD", "PATTERN", "HEAR"])
        #expect(UniverseRetrieval.terms(of: "Qui a entendu le motif et qu’est-ce que c’était ?") == ["ENTENDU", "MOTIF"])
        // A question made of stop words only matches nothing, even where the scripts are full of them.
        #expect(Self.rank("what is the of and").isEmpty)
        #expect(Self.rank("qui est le de la").isEmpty)
    }

    @Test func theRankingIsDeterministicAndTiesFollowTheMembershipThenTheSceneOrder() {
        let a = UniverseScriptText(path: "a.fountain", name: "a", text: "INT. ONE - DAY\n\nThe radio hums.\n\nINT. TWO - DAY\n\nThe radio hums.\n")
        let b = UniverseScriptText(path: "b.fountain", name: "b", text: "INT. THREE - DAY\n\nThe radio hums.\n")
        let first = Self.rank("radio", [a, b])
        #expect(Self.headings(first) == ["a · INT. ONE - DAY", "a · INT. TWO - DAY", "b · INT. THREE - DAY"])
        for _ in 0..<5 { #expect(Self.rank("radio", [a, b]) == first) }
        // The other membership order gives the other order.
        #expect(Self.headings(Self.rank("radio", [b, a])).first == "b · INT. THREE - DAY")
    }

    @Test func aBetterMatchComesFirst() {
        let a = UniverseScriptText(path: "a.fountain", name: "a", text: "INT. ONE - DAY\n\nThe radio hums.\n\nINT. TWO - DAY\n\nThe radio hums a pattern. The pattern again.\n")
        let found = Self.rank("radio pattern", [a])
        #expect(Self.headings(found) == ["a · INT. TWO - DAY", "a · INT. ONE - DAY"])
    }

    @Test func thePassagesStayUnderTheBudgetAndTheFirstAlwaysGoesIn() {
        let long = (0..<40).map { "Line \($0) of the radio scene with some words." }.joined(separator: "\n")
        let script = UniverseScriptText(
            path: "a.fountain", name: "a",
            text: (0..<10).map { "INT. PLACE \($0) - DAY\n\n\(long)\n" }.joined(separator: "\n"))
        let budget = 3_000
        let found = Self.rank("radio", [script], budget: budget)
        #expect(!found.isEmpty && found.count < 10)
        let sent = found.reduce(0) { $0 + $1.block.utf16.count + 2 }
        #expect(sent - 2 <= budget)
        // The next passage would have passed the budget.
        let all = Self.rank("radio", [script], budget: .max)
        #expect(all.count == 10)
        #expect(sent - 2 + all[found.count].block.utf16.count + 2 > budget || found.count == all.count)
        // A scene longer than the budget is cut to it, on a line, and still goes in.
        let tiny = Self.rank("radio", [script], budget: 200)
        #expect(tiny.count == 1)
        #expect(tiny[0].scene.text.utf16.count <= 200)
        #expect(tiny[0].scene.text.hasPrefix("INT. PLACE 0 - DAY"))
    }

    @Test func theBudgetIsTheAssistantContextsOwn() {
        #expect(maxBibleContextCharacters == 12_000)
        let line = Self.rank("pattern").first
        #expect(line?.label == "[Spin-off/Static.fountain · Static · EXT. CITY STREET - DAWN]")
        #expect(line?.block.hasPrefix("[Spin-off/Static.fountain · Static · EXT. CITY STREET - DAWN]\nEXT. CITY STREET - DAWN") == true)
    }
}

extension UniverseScriptText {
    func withText(_ text: String) -> UniverseScriptText { UniverseScriptText(path: path, name: name, text: text) }
}
