import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

enum Fixture {
    static func text(_ name: String) throws -> String {
        let dir = try #require(Bundle.module.resourceURL).appendingPathComponent("Fixtures")
        return decodeFountainText(try Data(contentsOf: dir.appendingPathComponent(name + ".fountain")))
    }
}

/// Navigator lists, current scene, stats tags: derived from the text through Core (I4).
@Suite struct AnalysisTests {
    @Test func navigatorListsMatchTheParse() throws {
        for name in ["complet", "generated-120pages", "dual-dialogue", "title-only", "empty"] {
            let text = try Fixture.text(name)
            let sp = parseScreenplay(text)
            let a = ScriptAnalysis(screenplay: sp)
            #expect(a.scenes.count == sp.scenes.count, "\(name): scenes")
            #expect(a.scenes.map(\.heading) == sp.scenes.map(\.heading), "\(name): headings")
            #expect(a.scenes.map(\.number) == sp.scenes.map(\.number), "\(name): numbers")
            #expect(a.characters.map(\.name) == sp.characters.keys, "\(name): characters")
            #expect(a.locations.map(\.name) == sp.locations.keys, "\(name): locations")
            // The outline interleaves sections and scenes in source order.
            let offsets = a.items.map { item -> Int in
                switch item {
                case .section(let s): return s.offset
                case .scene(let s): return s.offset
                }
            }
            #expect(offsets == offsets.sorted(), "\(name): outline order")
            #expect(a.items.filter { if case .scene = $0 { return true } else { return false } }.count == sp.scenes.count)
        }
    }

    @Test func sceneRowsCarryTheMockupFields() throws {
        let a = ScriptAnalysis(text: try Fixture.text("complet"))
        let first = try #require(a.scenes.first)
        #expect(first.title == "Cinéma Le Royal - Hall")
        #expect(first.length.hasSuffix("/8") || Int(first.length) != nil || first.length.contains(" "))
        #expect(first.colour == .interior)
        #expect(first.page == "1")
        let sections = a.items.compactMap { item -> OutlineSection? in if case .section(let s) = item { return s } else { return nil } }
        #expect(sections.contains { $0.title.uppercased().contains("ACTE I") })
    }

    @Test func eighthsLabels() {
        #expect(ScriptAnalysis.eighthsLabel(2) == "2/8")
        #expect(ScriptAnalysis.eighthsLabel(8) == "1")
        #expect(ScriptAnalysis.eighthsLabel(11) == "1 3/8")
        #expect(ScriptAnalysis.eighthsLabel(7) == "7/8")
    }

    @Test func currentSceneFromTheCaretOffset() throws {
        let a = ScriptAnalysis(text: try Fixture.text("generated-120pages"))
        let first = try #require(a.scenes.first)
        #expect(a.sceneIndex(at: 0) == nil || first.offset == 0)
        #expect(a.sceneIndex(at: first.offset - 1) == (first.offset == 0 ? nil : nil))
        for (i, s) in a.scenes.enumerated() {
            #expect(a.sceneIndex(at: s.offset) == i)
            #expect(a.sceneIndex(at: s.end - 1) == i)
            if i > 0 { #expect(a.sceneIndex(at: s.offset - 1) == i - 1) }
        }
        #expect(a.sceneIndex(at: Int.max / 2) == a.scenes.count - 1)
        // Page of an offset: monotonic and within range.
        let pages = a.scenes.map { a.pageIndex(at: $0.offset) }
        #expect(pages == pages.sorted())
        #expect(pages.last! < a.pageLabels.count)
    }

    @Test func statsTagsAreCoreStatistics() throws {
        let text = try Fixture.text("complet")
        let sp = parseScreenplay(text)
        let st = calculateStatistics(sp, format: .letter).statistics
        let a = ScriptAnalysis(screenplay: sp, format: .letter)
        let tags = a.stats.tags
        #expect(tags.count == 5)
        #expect(tags[0] == Loc.count("stats.pages", st.pageCount))
        #expect(tags[1] == "≈ " + Loc.format("stats.minutes", Int(st.estimatedMinutes.rounded())))
        #expect(tags[2] == Loc.count("stats.scenes", st.sceneCount))
        #expect(tags[3] == Loc.format("stats.words", StatsSummary.grouped(st.wordCount)))
        #expect(tags[4] == Loc.count("stats.characters", st.characterCount))
        #expect(a.stats.pages == st.pageCount && a.stats.words == st.wordCount)
    }

    @Test func sceneColourIsAutomatic() {
        #expect(sceneColourKind(intExt: .int, timeOfDay: "NUIT", mode: .intExt) == .interior)
        #expect(sceneColourKind(intExt: .ext, timeOfDay: "NUIT", mode: .intExt) == .exterior)
        #expect(sceneColourKind(intExt: .est, timeOfDay: nil, mode: .intExt) == .exterior)
        #expect(sceneColourKind(intExt: .intExt, timeOfDay: nil, mode: .intExt) == .mixed)
        #expect(sceneColourKind(intExt: nil, timeOfDay: nil, mode: .intExt) == .other)
        #expect(sceneColourKind(intExt: .int, timeOfDay: "JOUR", mode: .timeOfDay) == .day)
        #expect(sceneColourKind(intExt: .int, timeOfDay: "NIGHT", mode: .timeOfDay) == .night)
        #expect(sceneColourKind(intExt: .int, timeOfDay: "LATER", mode: .timeOfDay) == .other)
        #expect(sceneColourKind(intExt: .int, timeOfDay: "NIGHT", mode: .none) == .plain)
    }

    @Test func sceneInspectorFields() throws {
        let a = ScriptAnalysis(text: try Fixture.text("complet"))
        let withNote = try #require(a.scenes.first { !$0.notes.isEmpty })
        #expect(!withNote.notes[0].contains("[["))
        let withSpeech = try #require(a.scenes.first { !$0.characters.isEmpty })
        #expect(withSpeech.characters.allSatisfy { !$0.name.isEmpty })
    }
}

@MainActor
@Suite struct SessionTests {
    @Test func analysisFollowsEditsAndSupersedesStaleOnes() async throws {
        let model = SessionModel()
        model.analysisDelay = .milliseconds(20)
        var doc = LexDocument(text: try Fixture.text("complet"))
        await model.analyzeNow(doc)
        let before = model.analysis.scenes.count
        #expect(before > 0)
        // Two quick edits: only the last result may land.
        _ = doc.apply(TextEdit(range: doc.utf16Count..<doc.utf16Count, replacement: "\n\nINT. NEW PLACE - DAY\n\nHello.\n"))
        model.textChanged(doc)
        _ = doc.apply(TextEdit(range: doc.utf16Count..<doc.utf16Count, replacement: "\nEXT. OTHER PLACE - NIGHT\n\nBye.\n"))
        model.textChanged(doc)
        for _ in 0..<100 where model.analysis.scenes.count != before + 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.analysis.scenes.count == before + 2)
    }

    @Test func currentSceneStatusAndFilter() async throws {
        let model = SessionModel()
        await model.analyzeNow(LexDocument(text: try Fixture.text("complet")))
        let third = model.analysis.scenes[2]
        model.caretMoved(to: third.offset + 5)
        #expect(model.currentSceneIndex == 2)
        #expect(model.sceneStatus == Loc.format("status.scene", third.number, "\(model.analysis.scenes.count)"))
        #expect(model.pageStatus.hasPrefix("p. "))
        model.navigatorFilter = "cinema"  // accents ignored: "Cinéma"
        let scenes = model.visibleItems.compactMap { item -> OutlineScene? in if case .scene(let s) = item { return s } else { return nil } }
        #expect(!scenes.isEmpty && scenes.allSatisfy { ($0.heading + $0.synopsis).lowercased().folding(options: .diacriticInsensitive, locale: nil).contains("cinema") })
        model.navigatorFilter = "zzzz-no-match"
        #expect(model.visibleItems.isEmpty && model.visibleCharacters.isEmpty && model.visibleLocations.isEmpty)
    }

    @Test func wordsSinceOpen() async throws {
        let model = SessionModel()
        var doc = LexDocument(text: "INT. A - DAY\n\nOne two three.\n")
        await model.analyzeNow(doc)
        #expect(model.wordsSinceOpen == "+0")
        _ = doc.apply(TextEdit(range: doc.utf16Count..<doc.utf16Count, replacement: "\nFour five.\n"))
        await model.analyzeNow(doc)
        #expect(model.wordsSinceOpen == "+2")
    }
}
