import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

/// The Stats tab's figures come from the Core statistics (production pagination); the view only draws them.
@Suite struct StatsDigestTests {
    static let script = """
        # ACT ONE

        INT. KITCHEN - DAY

        ALICE
        Hello there.

        BOB
        First line
        second line

        EXT. STREET - NIGHT

        Rain falls on the empty street, and nobody is around to see it.

        ALICE
        Goodbye.

        # ACT TWO

        INT./EXT. CAR - DUSK

        BOB
        Wait!

        INT. OFFICE - CONTINUOUS

        ALICE
        Again.
        """

    @Test func figuresAreTheCoreStatistics() throws {
        let sp = parseScreenplay(Self.script)
        let a = ScriptAnalysis(screenplay: sp, format: .letter, minutesPerPage: 1.5)
        let core = calculateStatistics(sp, format: .letter, minutesPerPage: 1.5).statistics
        let d = a.digest
        #expect(a.statistics == core)
        #expect(d.pages == core.pageCount)
        #expect(d.minutes == Int(core.estimatedMinutes.rounded()))
        #expect(d.scenes == 4 && d.words == core.wordCount && d.characters == 2 && d.locations == core.locationCount)
        #expect(d.dialogueLines == core.dialogueLineCount)
        #expect(d.minutesPerPage == 1.5)
        #expect(d.actionPercent + d.dialoguePercent == 100)
        #expect(d.actionPercent == Int(core.actionPercent.rounded()))
        #expect(d.intExt.map(\.count) == [core.intExt.int, core.intExt.ext, core.intExt.mixed, core.intExt.other])
        #expect(d.timeOfDay.map(\.count) == [core.timeOfDay.day, core.timeOfDay.night, core.timeOfDay.other])
        #expect(d.intExt.map(\.count) == [2, 1, 1, 0])
        #expect(d.timeOfDay.map(\.count) == [1, 2, 1])
    }

    @Test func scenesAreGroupedByActAndKeepTheirScenesLength() {
        let a = ScriptAnalysis(text: Self.script)
        #expect(a.digest.acts.map(\.label) == ["ACT ONE", "ACT TWO"])
        #expect(a.digest.acts.map { $0.columns.count } == [2, 2])
        #expect(a.digest.hasActs)
        #expect(a.digest.acts.flatMap(\.columns).map(\.number) == a.scenes.map(\.number))
        #expect(a.digest.acts.flatMap(\.columns).map(\.eighths) == a.scenes.map(\.eighths))
        #expect(a.digest.acts.flatMap(\.columns).map(\.offset) == a.scenes.map(\.offset))
        #expect(a.digest.maxEighths == a.scenes.map(\.eighths).max())
        #expect(a.digest.longest == ScriptAnalysis.eighthsLabel(a.digest.maxEighths))
    }

    @Test func aScriptWithoutSectionsIsOneUnlabelledGroup() {
        let a = ScriptAnalysis(text: "INT. A - DAY\n\nText.\n\nEXT. B - NIGHT\n\nText.\n")
        #expect(a.digest.acts.count == 1 && a.digest.acts[0].label == nil && !a.digest.hasActs)
        #expect(a.digest.sceneCount == 2)
    }

    @Test func charactersAreRankedByDialogueLines() {
        let a = ScriptAnalysis(text: Self.script)
        // ALICE: 3 one-line speeches; BOB: a two-line speech and a one-line speech.
        #expect(a.digest.cast.map(\.name) == ["ALICE", "BOB"] || a.digest.cast.map(\.name) == ["BOB", "ALICE"])
        let lines = a.digest.cast.map(\.lines)
        #expect(lines == lines.sorted(by: >))
        #expect(a.digest.cast.reduce(0) { $0 + $1.lines } == a.digest.dialogueLines)
        #expect(a.digest.cast.first { $0.name == "BOB" }?.lines == 3)
        #expect(a.digest.cast.first { $0.name == "ALICE" }?.scenes == 3)
        for c in a.digest.cast { #expect(a.characters.first { $0.name == c.name }?.firstOffset == c.firstOffset) }
    }

    @Test func aLongScriptStaysCheap() throws {
        let text = try Fixture.text("generated-120pages")
        let started = ContinuousClock.now
        let a = ScriptAnalysis(text: text)
        let elapsed = ContinuousClock.now - started
        #expect(a.digest.sceneCount == a.scenes.count)
        #expect(a.digest.cast.count == a.characters.count)
        // The digest is part of the analysis that already runs off the main actor: it adds a pass over the scenes, not a parse.
        let digestStarted = ContinuousClock.now
        _ = StatsDigest(statistics: a.statistics!, scenes: a.scenes, items: a.items, characters: a.characters)
        let digestTime = ContinuousClock.now - digestStarted
        print("STATS-DIGEST analysis \(elapsed) digest alone \(digestTime) scenes \(a.scenes.count) cast \(a.characters.count)")
        #expect(digestTime < .milliseconds(100))
    }
}

/// The chart's drawing and hit test share one geometry.
@Suite struct StatsChartLayoutTests {
    @Test(arguments: [[3], [4, 7], [1, 1, 1], [40, 60, 30], [300, 400, 200], [1000]], [308.0, 120.0])
    func columnsStayInsideTheChartAndNeverOverlap(sizes: [Int], width: Double) {
        let r = StatsChartLayout.layout(actSizes: sizes, width: width)
        #expect(r.slots.count == sizes.reduce(0, +))
        #expect(r.actSpans.count == sizes.count && r.separators.count == sizes.count - 1)
        for (a, b) in zip(r.slots, r.slots.dropFirst()) { #expect(b.x >= a.x + a.width - 0.0001) }
        #expect(r.slots.allSatisfy { $0.width > 0 && $0.x >= 0 && $0.x + $0.width <= width + 0.0001 })
        // A separator sits between the last column of an act and the first of the next.
        for (i, x) in r.separators.enumerated() {
            let before = r.slots.last { $0.act == i }!
            let after = r.slots.first { $0.act == i + 1 }!
            #expect(before.x + before.width <= x && x <= after.x)
        }
    }

    @Test func aHitFindsTheColumnUnderThePointer() {
        let r = StatsChartLayout.layout(actSizes: [5, 5], width: 308)
        for (i, s) in r.slots.enumerated() {
            #expect(StatsChartLayout.index(at: s.x + s.width / 2, in: r.slots) == i)
        }
        #expect(StatsChartLayout.index(at: -20, in: r.slots) == nil)
        #expect(StatsChartLayout.index(at: 400, in: r.slots) == nil)
        let hairline = r.separators[0]
        #expect(StatsChartLayout.index(at: hairline, in: r.slots) == nil)
    }

    @Test func emptyAndTinyInputsGiveNothing() {
        #expect(StatsChartLayout.layout(actSizes: [], width: 300).slots.isEmpty)
        #expect(StatsChartLayout.layout(actSizes: [0, 0], width: 300).slots.isEmpty)
        #expect(StatsChartLayout.layout(actSizes: [3], width: 2).slots.isEmpty)
    }
}
