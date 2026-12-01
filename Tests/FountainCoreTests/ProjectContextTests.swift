import Foundation
import Testing

@testable import FountainCore

// Plan step 6: `ProjectContextBuilder`, the one function that assembles the assistant's context. Tables: order, switches,
// the budget cut (relevant sheets first), the collection note of the right collection, empty canon / ideas -> no part.

private func sheet(_ id: String, _ kind: BibleEntryKind, _ name: String, aliases: [String] = [], fields: [(String, String)] = [], relations: [BibleRelation] = []) -> BibleEntry {
    var map = OrderedMap<String>()
    for (k, v) in fields { map[k] = v }
    return BibleEntry(id: id, kind: kind, name: name, aliases: aliases, fields: map, relations: relations)
}

private func fullInput() -> ProjectContextInput {
    var manifest = ManifestFile(name: "P")
    manifest.brief = ProjectBrief(
        logline: "A courier hears a pattern.", themes: [BriefTheme(title: "Attention", text: "To hear is to notice.")],
        toneKeywords: ["Eerie calm", "Analogue"], references: [BriefReference(title: "Primer", year: "2004", note: "Rules first")])
    manifest.collections["Main story"] = CollectionNote(note: "Slow burn.", format: "Feature")
    manifest.collections["Spin-off"] = CollectionNote(note: "Handheld, dry humour.", format: "YouTube")
    let world = WorldFile(
        rules: [WorldRule(id: "r1", text: "The signal is only audible at the edge of light."), WorldRule(id: "r2", text: "The pattern is fixed.")],
        events: [WorldEvent(id: "e1", label: "Day 1", title: "Ada hears it", text: "On the rooftop.", sheets: ["b-ada", "gone"])])
    var bible = BibleFile()
    bible.entries = [
        sheet("b-mara", .character, "MARA", aliases: ["M"], fields: [("role", "Courier turned streamer.")], relations: [BibleRelation(target: "b-ada", text: "Listens to her"), BibleRelation(target: "gone", text: "x")]),
        sheet("b-ada", .character, "ADA", fields: [("role", "Hears at sunset.")]),
        sheet("b-roof", .location, "ROOFTOP", fields: [("atmosphere", "Sodium light.")]),
    ]
    var canon = CanonFile()
    canon.facts = [CanonFact(id: "f1", sheet: "b-ada", field: "fact", text: "Ada keeps an old antenna."), CanonFact(id: "f2", sheet: "gone", field: "fact", text: "Orphan.")]
    var ideas = IdeasFile()
    ideas.cards = [IdeaCard(id: "i2", kind: .question, text: "Who built the lights?", order: 2), IdeaCard(id: "i1", kind: .whatIf, text: "What if the pattern changes?", order: 1)]
    return ProjectContextInput(manifest: manifest, world: world, bible: bible, canon: canon, ideas: ideas, scriptPath: "Spin-off/Static.fountain", relevantNames: [])
}

@Suite struct ProjectContextBuilderTests {
    @Test func partsComeInTheFixedOrderAndTheTextIsTheirJoin() {
        let context = ProjectContextBuilder.build(fullInput())
        #expect(context.parts.map(\.key) == [.brief, .world, .sheets, .canon, .ideas])
        #expect(context.parts.map(\.title) == ["Brief", "World", "Sheets", "Canon", "Ideas"])
        #expect(context.text == context.parts.map(\.text).joined(separator: "\n\n"))
        #expect(context.parts.allSatisfy { $0.text.hasPrefix("[\($0.title)]\n") && $0.enabled })
        #expect(context.parts.allSatisfy { $0.tokenEstimate == approximateTokens($0.text) })
        #expect(context.tokenEstimate == context.parts.reduce(0) { $0 + $1.tokenEstimate })
    }

    @Test func theTextsAreExact() {
        let c = ProjectContextBuilder.build(fullInput())
        func text(_ k: ContextPartKey) -> String { c.parts.first { $0.key == k }?.text ?? "" }
        #expect(text(.brief) == """
            [Brief]
            Logline: A courier hears a pattern.
            Tone: Eerie calm, Analogue
            Themes:
            - Attention: To hear is to notice.
            References:
            - Primer (2004): Rules first
            Collection "Spin-off" (YouTube): Handheld, dry humour.
            """)
        #expect(text(.world) == """
            [World]
            Rule 1: The signal is only audible at the edge of light.
            Rule 2: The pattern is fixed.
            Event: Day 1 · Ada hears it — On the rooftop. [ADA]
            """)
        #expect(text(.sheets) == """
            [Sheets]
            MARA (character), also called M
            role: Courier turned streamer.
            relations:
            - ADA: Listens to her

            ADA (character)
            role: Hears at sunset.

            ROOFTOP (location)
            atmosphere: Sodium light.
            """)
        #expect(text(.canon) == "[Canon]\n- ADA · fact: Ada keeps an old antenna.")
        #expect(text(.ideas) == "[Ideas]\n- [whatIf] What if the pattern changes?\n- [question] Who built the lights?")
    }

    @Test func aSwitchedOffPartIsListedButNotInTheString() {
        for key in ContextPartKey.allCases {
            var input = fullInput()
            switch key {
            case .brief: input.manifest.context.brief = false
            case .world: input.manifest.context.world = false
            case .sheets: input.manifest.context.sheets = false
            case .canon: input.manifest.context.canon = false
            case .ideas: input.manifest.context.ideas = false
            }
            let c = ProjectContextBuilder.build(input)
            #expect(c.parts.count == 5)
            #expect(c.parts.first { $0.key == key }?.enabled == false)
            let off = c.parts.first { $0.key == key }!
            #expect(!c.text.contains(off.text), "\(key) is absent from the string")
            #expect(c.included.map(\.key) == ContextPartKey.allCases.filter { $0 != key })
            #expect(c.tokenEstimate == c.included.reduce(0) { $0 + $1.tokenEstimate })
        }
        var none = fullInput()
        none.manifest.context.brief = false; none.manifest.context.world = false; none.manifest.context.sheets = false
        none.manifest.context.canon = false; none.manifest.context.ideas = false
        let c = ProjectContextBuilder.build(none)
        #expect(c.text == "" && c.included.isEmpty && c.tokenEstimate == 0)
    }

    @Test func emptyCanonAndIdeasMakeNoPartAndAnEmptyProjectMakesNone() {
        var input = fullInput()
        input.canon = CanonFile(); input.ideas = IdeasFile()
        #expect(ProjectContextBuilder.build(input).parts.map(\.key) == [.brief, .world, .sheets])
        // A canon of facts about deleted sheets only is also empty.
        input.canon.facts = [CanonFact(id: "f", sheet: "gone", field: "fact", text: "x")]
        #expect(!ProjectContextBuilder.build(input).parts.contains { $0.key == .canon })
        #expect(ProjectContextBuilder.build(ProjectContextInput()).parts.isEmpty)
        #expect(ProjectContextBuilder.build(ProjectContextInput()).text == "")
    }

    @Test func theCollectionNoteIsTheCurrentScriptsCollection() {
        func brief(_ path: String?) -> String {
            var input = fullInput()
            input.scriptPath = path
            return ProjectContextBuilder.build(input).parts[0].text
        }
        #expect(brief("Main story/Pilot.fountain").contains("Collection \"Main story\" (Feature): Slow burn."))
        #expect(!brief("Main story/Pilot.fountain").contains("Handheld"))
        #expect(brief("Spin-off/Static.fountain").contains("Handheld, dry humour."))
        #expect(!brief("Spin-off/Static.fountain").contains("Slow burn."))
        // A script at the root, or in a collection without a note, gets no collection line.
        #expect(!brief("Root.fountain").contains("Collection"))
        #expect(!brief("Other/Ep.fountain").contains("Collection"))
        #expect(!brief(nil).contains("Collection"))
        // A note with only a format still tells the format.
        var input = fullInput()
        input.manifest.collections["Other"] = CollectionNote(note: "", format: "Series")
        input.scriptPath = "Other/Ep.fountain"
        #expect(ProjectContextBuilder.build(input).parts[0].text.hasSuffix("Collection \"Other\" (Series)"))
    }

    @Test func relevantSheetsComeFirstThenTheRestInTheBiblesOrder() {
        func order(_ names: [String]) -> [String] {
            var input = fullInput()
            input.relevantNames = names
            let text = ProjectContextBuilder.build(input).parts.first { $0.key == .sheets }!.text
            return text.components(separatedBy: "\n\n").map { $0.components(separatedBy: " (").first!.replacingOccurrences(of: "[Sheets]\n", with: "") }
        }
        #expect(order([]) == ["MARA", "ADA", "ROOFTOP"])
        #expect(order(["ada"]) == ["ADA", "MARA", "ROOFTOP"])
        #expect(order(["Rooftop", "ADA"]) == ["ADA", "ROOFTOP", "MARA"], "relevant ones keep the bible's order among themselves")
        #expect(order(["m"]) == ["MARA", "ADA", "ROOFTOP"], "an alias makes its sheet relevant (folded)")
        #expect(order(["Adà"]) == ["ADA", "MARA", "ROOFTOP"], "accents are folded")
        #expect(order(["nobody"]) == ["MARA", "ADA", "ROOFTOP"])
    }

    @Test func theBudgetCutKeepsTheRelevantSheetsAndTheFirstAlwaysGoesIn() {
        var input = fullInput()
        // 40 sheets of ~700 characters: far more than the 12 000 of the budget.
        input.bible.entries = (0..<40).map { sheet("b\($0)", .character, "NAME\($0)", fields: [("role", String(repeating: "x", count: 700))]) }
        let plain = ProjectContextBuilder.build(input).parts.first { $0.key == .sheets }!.text
        #expect(plain.utf16.count <= maxBibleContextCharacters + 20)
        #expect(plain.contains("NAME0 (character)") && !plain.contains("NAME39 (character)"))
        input.relevantNames = ["name39"]
        let relevant = ProjectContextBuilder.build(input).parts.first { $0.key == .sheets }!.text
        #expect(relevant.hasPrefix("[Sheets]\nNAME39 (character)"), "a relevant sheet at the end of the bible survives the cut, first")
        #expect(relevant.utf16.count <= maxBibleContextCharacters + 20)
        #expect(!relevant.contains("NAME38 (character)") || relevant.contains("NAME0 (character)"))
        // One sheet longer than the budget still goes in (an empty context makes a model invent).
        input.bible.entries = [sheet("big", .character, "BIG", fields: [("role", String(repeating: "y", count: 20_000))])]
        input.relevantNames = []
        #expect(ProjectContextBuilder.build(input).parts.first { $0.key == .sheets }!.text.contains("BIG (character)"))
        #expect(maxBibleContextCharacters == 12_000)
    }

    @Test func theBudgetAppliesToEveryListShapedPart() {
        var input = fullInput()
        input.canon.facts = (0..<400).map { CanonFact(id: "f\($0)", sheet: "b-ada", field: "fact", text: String(repeating: "z", count: 100)) }
        input.ideas.cards = (0..<400).map { IdeaCard(id: "i\($0)", kind: .idea, text: String(repeating: "w", count: 100), order: $0) }
        input.world.rules = (0..<400).map { WorldRule(id: "r\($0)", text: String(repeating: "v", count: 100)) }
        let c = ProjectContextBuilder.build(input)
        for key in [ContextPartKey.world, .canon, .ideas] {
            let text = c.parts.first { $0.key == key }!.text
            #expect(text.utf16.count <= maxBibleContextCharacters + 20, "\(key)")
        }
    }

    @Test func tokenEstimateIsTheExistingEstimator() {
        let c = ProjectContextBuilder.build(fullInput())
        for part in c.parts { #expect(part.tokenEstimate == max(1, Int((Double(part.text.unicodeScalars.count) / 3.5).rounded(.up)))) }
    }

    @Test func wrapPutsTheContextBeforeThePromptAndAnEmptyOneChangesNothing() {
        #expect(ProjectContextBuilder.wrap("", around: "PROMPT") == "PROMPT")
        #expect(ProjectContextBuilder.wrap("CTX", around: "PROMPT") == "<project>\nCTX\n</project>\n\nPROMPT")
    }

    @Test func theBuilderIsPure() {
        let input = fullInput()
        #expect(ProjectContextBuilder.build(input) == ProjectContextBuilder.build(input))
    }
}
