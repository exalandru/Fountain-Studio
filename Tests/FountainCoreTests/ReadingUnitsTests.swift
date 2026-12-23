import Foundation
import Testing

@testable import FountainCore

// Read aloud: what is read is the script's own text, in order (R5), and a parenthetical is never read.

struct ReadingUnitsTests {
    /// The independent recount: from the parse alone, what a reading must say.
    private func expected(_ screenplay: Screenplay) -> String {
        let silent: Set<ElementKind> = [.character, .parenthetical, .note, .boneyard, .section, .synopsis, .pageBreak]
        return screenplay.elements.filter { !silent.contains($0.kind) }
            .flatMap { $0.text.split(separator: "\n", omittingEmptySubsequences: false).map { stripEmphasis(String($0)) } }
            .joined(separator: " ").replacingOccurrences(of: "\u{FEFF}", with: "")
            .split(whereSeparator: { " \t\r\n".unicodeScalars.contains($0.unicodeScalars.first!) }).joined(separator: " ")
    }

    @Test(arguments: Resources.fixtureNames) func everyFixtureIsReadWholeAndInOrder(_ name: String) throws {
        let screenplay = parseScreenplay(try Resources.fixtureText(name))
        let units = readingUnits(screenplay)
        #expect(exactlyEqual(units.map(\.text).joined(separator: " "), expected(screenplay)))
        #expect(units.allSatisfy { !$0.text.isEmpty && !$0.text.contains("[[") && !$0.text.contains("/*") })
        #expect(zip(units, units.dropFirst()).allSatisfy { $0.range.from < $1.range.from })
        // Dialogue only is the spoken part of the same list; announcing names only adds name units.
        let dialogue = readingUnits(screenplay, options: ReadingOptions(dialogueOnly: true))
        #expect(dialogue == units.filter { $0.speaker != nil })
        let announced = readingUnits(screenplay, options: ReadingOptions(announceNames: true))
        #expect(announced.filter { $0.kind != .name } == units)
    }

    private let script = """
        Title: The Signal
        Author: Nobody

        # ACT ONE

        = She waits.

        INT. HALL - DAY

        Mara *waits*. [[not this]]

        /* nor
        this */

        MARA (V.O.)
        (angrily, to Jonas)
        Go _away_.
        (not sad)
        Now.

        JONAS (CONT'D)
        (à voix basse)
        No.
        ~La la la
        Never.

        BRICK
        Screw retirement.

        STEEL ^
        Screw retirement too.

        > THE END <

        > CUT TO:

        .FORCED HEADING

        !FORCED ACTION

        @McCOY
        It's me.

        ===
        """

    @Test func theScriptIsAttributedAndNothingElseIsRead() {
        let units = readingUnits(parseScreenplay(script))
        #expect(
            units.map { "\($0.speaker ?? "-"): \($0.text)" } == [
                "-: INT. HALL - DAY", "-: Mara waits.", "MARA: Go away.", "MARA: Now.", "JONAS: No.", "JONAS: La la la", "JONAS: Never.",
                "BRICK: Screw retirement.", "STEEL: Screw retirement too.", "-: THE END", "-: CUT TO:", "-: FORCED HEADING",
                "-: FORCED ACTION", "McCOY: It's me.",
            ])
        #expect(units.map(\.kind).contains(.lyrics))
        #expect(units.first { $0.text == "Go away." }?.cues == [.angry])
        #expect(units.first { $0.text == "Now." }?.cues == [])
        #expect(units.first { $0.text == "No." }?.cues == [.whisper])
        #expect(units.first?.scene == 1)
        #expect(units.last?.scene == 2)
        let all = units.map(\.text).joined(separator: " ")
        for absent in ["V.O.", "CONT", "not this", "nor", "Jonas", "sad", "voix", "Signal", "Nobody", "ACT ONE", "waits.*", "^"] {
            #expect(!all.contains(absent), "\(absent)")
        }
    }

    @Test func namesAreAnnouncedByTheNarrator() {
        let units = readingUnits(parseScreenplay("MARA (O.S.)\nYes.\n"), options: ReadingOptions(dialogueOnly: true, announceNames: true))
        #expect(units.map(\.text) == ["Mara", "Yes."])
        #expect(units.map(\.speaker) == [nil, "MARA"])
    }

    @Test func offsetsPointAtTheElement() {
        let text = "INT. A - DAY\n\n😀 and more.\n"
        let unit = readingUnits(parseScreenplay(text))[1]
        #expect(String(decoding: Array(text.utf16)[unit.range.from..<unit.range.to], as: UTF16.self) == "😀 and more.")
    }

    @Test(arguments: [
        ("(angry)", [ReadingCue.angry]), ("(En colère)", [.angry]), ("(très triste)", [.sad]), ("(a bit tired, slowly)", [.tired, .slow]),
        ("(whispering and laughing)", [.whisper, .laugh]), ("(beat)", [.pause]), ("(Un temps.)", [.pause]), ("(soupire)", [.sigh]),
        ("(not angry)", []), ("(to the angry man)", []), ("(into the phone)", []), ("()", []), ("[emotion=angry]", []),
    ] as [(String, [ReadingCue])])
    func parentheticalsMapToTheSmallVocabulary(_ text: String, _ cues: [ReadingCue]) {
        #expect(readingCues(text) == cues)
    }

    // MARK: Reading voices in the companion files

    @Test func chosenVoicesRoundTripAndAreAbsentUntilChosen() throws {
        var file = ScriptFile()
        #expect(!file.encoded().contains("reading"))
        var voices = OrderedMap<String>()
        voices["mistral"] = "voice_592"
        file.readingVoices[""] = voices
        file.readingVoices["MARA"] = voices
        #expect(try ScriptFile(decoding: file.encoded()) == file)
        let damaged = try ScriptFile(decoding: #"{"format":2,"reading":{"voices":{"A":{"mistral":4},"B":{"x":"v"}},"later":1}}"#)
        #expect(damaged.readingVoices.keys == ["B"])
        #expect(damaged.encoded().contains("\"later\": 1"))

        var bible = BibleFile(entries: [BibleEntry(id: "a", kind: .character, name: "MARA")])
        #expect(!bible.encoded().contains("readingVoices"))
        bible.entries[0].readingVoices = voices
        #expect(try BibleFile(decoding: bible.encoded()) == bible)
    }
}
