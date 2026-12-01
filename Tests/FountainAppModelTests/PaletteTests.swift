import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

@Suite struct PaletteTests {
    static let script = """
        INT. TRAIN PLATFORM - NIGHT

        THE TRAVELLER
        Where is the train?

        EXT. CITY STREET - DAY

        MARA
        Hello.

        INT. CINÉMA LE ROYAL - SOIR

        MARA
        Encore.
        """

    static var analysis: ScriptAnalysis { ScriptAnalysis(text: script) }

    func sections(_ q: String) -> [PaletteSection] {
        let a = Self.analysis
        return PaletteEngine.sections(query: q, scenes: a.scenes, characters: a.characters)
    }

    @Test func queryFindsSceneCharacterAndCommandInMockupOrder() {
        let s = sections("tra")
        #expect(s.map(\.kind) == [.scene, .character, .command], "a command matches: no Ask row")
        #expect(s[0].items.first?.title == "1 · Train Platform")
        #expect(s[0].items.count == 1, "scattered letters of a heading are not a match")
        #expect(s[1].items.first?.title == "THE TRAVELLER")
        #expect(s[2].items.contains { $0.action == .run(.setElement(.transition)) })
    }

    /// Plan step 7: when no command matches, a project member's palette offers to ask the universe. The row names the question and
    /// carries it as an action; choosing it is the author's act (the view runs it), nothing here sends.
    @Test func whenNoCommandMatchesAProjectMemberIsOfferedTheAskRow() {
        let a = Self.analysis
        let q = "who has heard the pattern?"
        let member = PaletteEngine.sections(query: q, scenes: a.scenes, characters: a.characters, canAsk: true)
        let row = member.first { $0.kind == .assistant }?.items.first
        #expect(row?.action == .ask(q) && row?.enabled == true)
        #expect(row?.title == Loc.format("palette.assistant.ask", q))
        #expect(row?.title.contains("Ask the universe") == true)
        // A loose script has no universe: no row. A matching command: no row.
        #expect(!PaletteEngine.sections(query: q, scenes: a.scenes, characters: a.characters, canAsk: false).contains { $0.kind == .assistant })
        #expect(!PaletteEngine.sections(query: "timeline", scenes: a.scenes, characters: a.characters, canAsk: true).contains { $0.kind == .assistant })
        // An empty query has no row either.
        #expect(!PaletteEngine.sections(query: "  ", scenes: a.scenes, characters: a.characters, canAsk: true).contains { $0.kind == .assistant })
    }

    @Test func matchedRangesAreUTF16RangesOfTheTitle() {
        let item = sections("tra")[0].items[0]
        let ns = item.title as NSString
        #expect(item.matched.count == 1)
        #expect(ns.substring(with: NSRange(location: item.matched[0].lowerBound, length: item.matched[0].count)) == "Tra")
    }

    @Test func accentsAndCaseAreIgnored() {
        #expect(sections("cinema").first?.items.first?.title == "3 · Cinéma Le Royal")
        #expect(sections("CINÉMA").first?.items.first?.title == "3 · Cinéma Le Royal")
    }

    @Test func aSceneIsFoundByItsHeadingText() {
        // "night" is only in the heading (time of day), not in the label "1 · Train Platform".
        #expect(sections("night").first?.items.map(\.title) == ["1 · Train Platform"])
    }

    @Test func subsequenceMatchesWhenNoSubstringDoes() {
        let m = PaletteEngine.match("tpl", in: "Train Platform")
        #expect(m != nil)
        #expect(PaletteEngine.match("xyz", in: "Train Platform") == nil)
        // A contiguous hit outranks a scattered one.
        #expect(PaletteEngine.match("train", in: "Train Platform")!.score > PaletteEngine.match("tpm", in: "Train Platform")!.score)
        // A hit at the start of a word outranks one inside a word.
        #expect(PaletteEngine.match("pla", in: "Train Platform")!.score > PaletteEngine.match("lat", in: "Train Platform")!.score)
    }

    @Test func emptyQueryListsScenesAndCommandsWithoutAssistantRow() {
        let s = sections("")
        #expect(s.first?.kind == .scene)
        #expect(!s.contains { $0.kind == .assistant })
        #expect(s.first(where: { $0.kind == .scene })!.items.count == 3)
    }

    @Test func commandsShowTheirShortcuts() {
        let s = sections("timeline")
        let cmd = s.first { $0.kind == .command }?.items.first
        #expect(cmd?.title == "Show Timeline")
        #expect(cmd?.shortcut == "⌘3")
        let tw = sections("typewriter").first { $0.kind == .command }?.items.first
        #expect(tw?.shortcut == "⌥⌘T")  // as the Display options popover of the mockup
    }

    @Test func groupsAreCapped() {
        let a = ScriptAnalysis(text: (0..<20).map { "INT. PLACE \($0) - DAY\n\nAction.\n" }.joined(separator: "\n"))
        let s = PaletteEngine.sections(query: "place", scenes: a.scenes, characters: [])
        #expect(s.first?.items.count == PaletteEngine.sceneLimit)
        // Equal scores keep script order.
        #expect(s.first?.items.first?.title.hasSuffix("Place 0") == true)
    }

    @Test func goToActionsCarryTheOffsets() {
        let a = Self.analysis
        let s = sections("mara")
        #expect(s.first { $0.kind == .character }?.items.first?.action == .goTo(offset: a.scenes[1].offset))
    }

    @Test func disabledCommandsAreFlaggedByTheCaller() {
        let a = Self.analysis
        let s = PaletteEngine.sections(query: "line", scenes: a.scenes, characters: a.characters) { c in
            if case .setElement = c { return false }
            return true
        }
        #expect(s.first { $0.kind == .command }?.items.allSatisfy { !$0.enabled } == true)
    }
}
