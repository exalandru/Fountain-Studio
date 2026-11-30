import Foundation
import Testing

import FountainCore

// Step 7: the Board / Timeline choices (grouping, filter, lanes) in `project.json` — a minor addition to
// format 1 — and I6 on every bible fixture.

@Suite struct ViewChoicesTests {
    @Test func defaultsAreActCharactersAndNoFilter() throws {
        let project = try ProjectFile(decoding: "{\"format\":1}")
        #expect(project.view.corkboard.grouping == .act)
        #expect(project.view.corkboard.filter == "")
        #expect(project.view.timeline.lanes == .characters)
    }

    @Test func choicesRoundTripThroughTheEncodedFile() throws {
        var project = ProjectFile()
        project.view.corkboard.grouping = .location
        project.view.corkboard.filter = "rooftop é"
        project.view.corkboard.colorMode = .timeOfDay
        project.view.timeline.lanes = .colour
        let text = project.encoded()
        let back = try ProjectFile(decoding: text)
        #expect(back == project)
        #expect(back.encoded() == text, "a second pass changes nothing")
        #expect(text.contains("\"grouping\": \"location\""))
        #expect(text.contains("\"lanes\": \"colour\""))
    }

    @Test func invalidChoicesReadAsTheDefaultAndTheFilterIsCut() throws {
        let long = String(repeating: "x", count: 260)
        let project = try ProjectFile(
            decoding: "{\"format\":1,\"view\":{\"corkboard\":{\"grouping\":\"zebra\",\"filter\":\"\(long)\"},\"timeline\":{\"lanes\":7}}}")
        #expect(project.view.corkboard.grouping == .act)
        #expect(project.view.corkboard.filter.utf16.count == 200)
        #expect(project.view.timeline.lanes == .characters)
        let notAString = try ProjectFile(decoding: "{\"format\":1,\"view\":{\"corkboard\":{\"filter\":3}}}")
        #expect(notAString.view.corkboard.filter == "")
    }

    @Test func unknownFieldsNextToTheChoicesAreKept() throws {
        let text = "{\"format\":1,\"view\":{\"corkboard\":{\"grouping\":\"character\",\"later\":{\"a\":[1]}},\"timeline\":{\"lanes\":\"locations\",\"zoomMode\":\"fit\"}}}"
        let first = try ProjectFile(decoding: text)
        #expect(first.view.corkboard.grouping == .character)
        let encoded = first.encoded()
        #expect(encoded.contains("\"later\""))
        #expect(encoded.contains("\"zoomMode\": \"fit\""))
        #expect(try ProjectFile(decoding: encoded).encoded() == encoded)
    }

    @Test func aFileWrittenBeforeTheChoicesExistedKeepsItsOtherValues() throws {
        let old = "{\"format\":1,\"view\":{\"corkboard\":{\"colorMode\":\"none\",\"cardWidth\":300},\"timeline\":{\"zoom\":1.5}}}"
        let project = try ProjectFile(decoding: old)
        #expect(project.view.corkboard.colorMode == .none)
        #expect(project.view.corkboard.cardWidth == 300)
        #expect(project.view.timeline.zoom == 1.5)
        #expect(project.view.corkboard.grouping == .act)
    }
}

/// I6 on every bible fixture: what the reader keeps is written back byte-stable, and unknown fields of the
/// root and of the entries come back untouched.
@Suite struct BibleFixtureStabilityTests {
    static let names = CompanionResources.names("json", in: "electron", "bible")

    @Test(arguments: names) func everyFixtureReachesAFixedPoint(_ name: String) throws {
        let text = try CompanionResources.text("electron", "bible", file: "\(name).json")
        let bible = ElectronImport.bible(from: ElectronBible.parse(text)).canonicallyOrdered()
        let once = bible.encoded()
        let reread = try BibleFile(decoding: once)
        #expect(reread == bible, "bible/\(name)")
        #expect(reread.canonicallyOrdered().encoded() == once, "bible/\(name): a second pass changes nothing")
    }

    @Test func unknownFieldsSurviveWhileOtherEntriesAreEdited() throws {
        let text = """
            {"format":1,"schema":{"v":[1,2]},"entries":[
              {"id":"bib-a","kind":"character","name":"ALICE","mood":{"x":[1]},"aliases":[],"image":null,"fields":{},"draftedAt":null,"updatedAt":1},
              {"id":"bib-b","kind":"location","name":"BAR","tags":["t"],"aliases":[],"image":null,"fields":{},"draftedAt":null,"updatedAt":2}]}
            """
        var bible = try BibleFile(decoding: text)
        bible.entries[1].name = "BARN"
        let out = try JSONValue.parse(try BibleFile(decoding: bible.encoded()).encoded()).objectValue
        #expect(out?["schema"] == (try JSONValue.parse("{\"v\":[1,2]}")))
        let entries = out?["entries"]?.arrayValue
        #expect(entries?.first?.objectValue?["mood"] == (try JSONValue.parse("{\"x\":[1]}")))
        #expect(entries?.last?.objectValue?["tags"] == (try JSONValue.parse("[\"t\"]")))
    }
}
