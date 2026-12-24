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
    @Test @MainActor func theInspectorStartsClosedInEveryView() {
        let model = SessionModel()
        for view in ShellView.allCases { model.view = view; #expect(!model.inspectorShown) }
        // The sheets' one and the script's one keep the author's choice apart.
        model.view = .bible
        model.inspectorShown = true
        #expect(model.showSheetInspector && !model.showInspector)
        model.view = .script
        #expect(!model.inspectorShown)
    }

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

/// French wording: a location of the script is a « lieu », never a « décor ».
@Suite struct FrenchWordingTests {
    private func french() throws -> [String: String] {
        let bundle = FountainAppModelInfo.resourceBundle
        let path = try #require(bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "fr"))
        return try #require(NSDictionary(contentsOfFile: path) as? [String: String])
    }

    @Test func locationsAreLieuxInFrench() throws {
        let fr = try french()
        #expect(fr["navigator.locations"] == "Lieux")
        #expect(fr["navigator.filter.locations"] == "Filtrer les lieux")
        #expect(fr["board.group.location"] == "Lieu")
        #expect(fr["board.locations"] == "%d lieux")
        #expect(fr["board.locations.one"] == "%d lieu")
        #expect(fr["timeline.lanes.locations"] == "Lieux")
        #expect(fr["bible.tab.locations"] == "Lieux")
        #expect(fr["bible.new.locations"] == "Nouveau lieu")
        #expect(fr["bible.kind.location"] == "Lieu")
        #expect(!fr.values.contains { $0.lowercased().contains("décor") })
    }
}

/// Resizable sidebars: defaults are the mockup's, widths are clamped, stored app-wide and reset by a double click.
@MainActor @Suite struct SidebarLayoutTests {
    private func suite() -> (UserDefaults, String) {
        let name = testSuite("fs-sidebar-test")
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func defaultsClampStoreAndReset() {
        let (d, name) = suite()
        defer { d.removePersistentDomain(forName: name) }
        let layout = SidebarLayout(defaults: d)
        #expect(layout.navigator == 272 && layout.inspector == 340)
        layout.set(.navigator, 10, windowWidth: 1440)
        #expect(layout.navigator == SidebarLayout.navigatorMin)
        layout.set(.navigator, 5000, windowWidth: 1440)
        #expect(layout.navigator == 480)
        layout.set(.inspector, 5000, windowWidth: 1000)
        // 40 % of the window, and the script column keeps its room beside the navigator.
        #expect(layout.inspector <= 400 && layout.inspector + layout.navigator + SidebarLayout.scriptMin <= 1000 + 0.5 || layout.inspector == SidebarLayout.inspectorMin)
        layout.set(.navigator, 300, windowWidth: 1440)
        #expect(SidebarLayout(defaults: d).navigator == 300, "stored app-wide: a new window reads it")
        layout.reset(.navigator)
        #expect(layout.navigator == 272)
        #expect(SidebarLayout(defaults: d).navigator == 272)
        d.set(Double.nan, forKey: "layout.inspectorWidth")
        #expect(SidebarLayout(defaults: d).inspector == 340)
        d.set(99999.0, forKey: "layout.inspectorWidth")
        #expect(SidebarLayout(defaults: d).inspector == SidebarLayout.inspectorCap)
    }
}

/// Tool popovers: placed under the selection, movable, never outside the window (ADR 0001, tool family).
@Suite struct ToolPlacementTests {
    let area = CGSize(width: 800, height: 700)
    let card = CGSize(width: 380, height: 300)

    @Test func opensUnderTheSelectionAndAboveWhenThereIsNoRoom() {
        let low = ToolPlacement.anchored(selection: CGRect(x: 200, y: 100, width: 50, height: 20), size: card, in: area)
        #expect(low == CGPoint(x: 170, y: 130))
        let high = ToolPlacement.anchored(selection: CGRect(x: 200, y: 560, width: 50, height: 20), size: card, in: area)
        #expect(high.y == 208 && high.x == 170)
    }

    @Test func aDraggedPositionIsKeptAndAlwaysContained() {
        let selection = CGRect(x: 200, y: 100, width: 50, height: 20)
        #expect(ToolPlacement.resolve(kept: CGPoint(x: 300, y: 200), selection: selection, size: card, in: area) == CGPoint(x: 300, y: 200))
        // Thrown at each corner and far outside: it lands on the nearest inside position.
        for (kept, expected) in [
            (CGPoint(x: -500, y: -500), CGPoint(x: 8, y: 60)), (CGPoint(x: 5000, y: -500), CGPoint(x: 800 - 380 - 8, y: 60)),
            (CGPoint(x: -500, y: 5000), CGPoint(x: 8, y: 700 - 300 - 8)), (CGPoint(x: 5000, y: 5000), CGPoint(x: 800 - 380 - 8, y: 700 - 300 - 8)),
        ] {
            #expect(ToolPlacement.resolve(kept: kept, selection: selection, size: card, in: area) == expected)
        }
        // A window shrunk below the popover's own size: still a valid (non-negative) position.
        let tiny = ToolPlacement.clamp(CGPoint(x: 300, y: 300), size: card, in: CGSize(width: 300, height: 200))
        #expect(tiny.x == 8 && tiny.y == 60)
        // The kept position is not altered by a small window: enlarging gives it back.
        let kept = CGPoint(x: 400, y: 300)
        #expect(ToolPlacement.resolve(kept: kept, selection: .zero, size: card, in: CGSize(width: 500, height: 400)) != kept)
        #expect(ToolPlacement.resolve(kept: kept, selection: .zero, size: card, in: area) == kept)
    }
}
