import CoreGraphics
import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

/// Step 6: grouping, drop resolution and the timeline's geometry, derived from the text (I4).
@Suite struct BoardModelTests {
    static let acts = "# ACT ONE\n\n= The start.\n\nINT. CAFE - DAY\n\n= S1.\n\nJULIE\nHi.\n\nMARC\nHello.\n\nEXT. STREET - NIGHT\n\nJULIE\nRun.\n\n## Sequence\n\nINT. CAFE - NIGHT\n\nAction.\n\n# ACT TWO\n\nEXT. ROOF - DAY\n\nMARC\nUp.\n\nINT. CAVE - DAY\n\nAction.\n"

    func analysis(_ text: String = acts) -> ScriptAnalysis { ScriptAnalysis(text: text) }

    @Test func actsGroupScenesUnderTheirTopLevelSection() {
        let g = BoardModel.groups(analysis(), by: .act)
        #expect(g.map(\.title) == ["ACT ONE", "ACT TWO"])
        #expect(g.map(\.synopsis) == ["The start.", ""])
        // The sub-section does not split the act.
        #expect(g.map(\.sceneIndexes) == [[0, 1, 2], [3, 4]])
    }

    @Test func sceneBeforeTheFirstActGetsAnUntitledGroup() {
        let g = BoardModel.groups(analysis("INT. A - DAY\n\na\n\n# ACT\n\nINT. B - DAY\n\nb\n"), by: .act)
        #expect(g.map(\.title) == ["", "ACT"])
        #expect(g.map(\.sceneIndexes) == [[0], [1]])
    }

    @Test func aScriptWithoutSectionsIsOneUntitledGroup() {
        let g = BoardModel.groups(analysis("INT. A - DAY\n\na\n\nINT. B - DAY\n\nb\n"), by: .act)
        #expect(g.count == 1)
        #expect(g[0].title == "")
        #expect(g[0].sceneIndexes == [0, 1])
    }

    @Test func locationsGroupByTitleInOrderOfAppearance() {
        let g = BoardModel.groups(analysis(), by: .location)
        #expect(g.map(\.title) == ["Cafe", "Street", "Roof", "Cave"])
        #expect(g[0].sceneIndexes == [0, 2])
    }

    @Test func charactersGroupBySceneCountAndASceneIsInEachOfItsCast() {
        let g = BoardModel.groups(analysis(), by: .character)
        #expect(g.map(\.title) == ["JULIE", "MARC"])
        #expect(g[0].sceneIndexes == [0, 1])
        #expect(g[1].sceneIndexes == [0, 3])
    }

    @Test func filterKeepsMatchingScenesAcrossGroupingsAndDropsEmptyGroups() {
        let a = analysis()
        let byAct = BoardModel.groups(a, by: .act, filter: "roof")
        #expect(byAct.map(\.title) == ["ACT TWO"])
        #expect(byAct[0].sceneIndexes == [3])
        #expect(BoardModel.groups(a, by: .act, filter: "s1").map(\.sceneIndexes) == [[0]])  // synopsis
        #expect(BoardModel.groups(a, by: .location, filter: "marc").flatMap(\.sceneIndexes).sorted() == [0, 3])  // cast
        #expect(BoardModel.groups(a, by: .act, filter: "zzz").isEmpty)
    }

    @Test func actOfSceneFollowsTheGroups() {
        #expect(BoardModel.actOfScene(analysis()) == [0, 0, 0, 1, 1])
    }

    // MARK: Drops

    /// A 4-column board: cards 0...3 in a row, 4...5 below; 100 x 80 cards, 10 apart.
    static func frames(_ n: Int, columns: Int = 4) -> [DropFrame] {
        (0..<n).map { i in
            DropFrame(scene: i, rect: CGRect(x: CGFloat(i % columns) * 110, y: CGFloat(i / columns) * 90, width: 100, height: 80))
        }
    }

    @Test func theNearestCardAndTheSideChooseTheSlot() throws {
        let f = Self.frames(6)
        let actOf = [0, 0, 0, 0, 1, 1]
        let right = try #require(BoardModel.dropTarget(at: CGPoint(x: 280, y: 40), frames: f, dragging: 0, actOf: actOf))
        #expect(right.slot == .after(2))
        #expect(right.side == .trailing)
        let left = try #require(BoardModel.dropTarget(at: CGPoint(x: 230, y: 40), frames: f, dragging: 0, actOf: actOf))
        #expect(left.slot == .before(2))
        // Below the row: the second row's cards.
        let below = try #require(BoardModel.dropTarget(at: CGPoint(x: 5, y: 100), frames: f, dragging: 0, actOf: actOf))
        #expect(below.slot == .before(4))
    }

    @Test func gapsAroundTheDraggedCardAreNotMoves() {
        let f = Self.frames(6)
        let actOf = [0, 0, 0, 0, 1, 1]
        // Card 1 dragged: before/after itself, before 2 and after 0 are the same place.
        for p in [CGPoint(x: 115, y: 40), CGPoint(x: 195, y: 40), CGPoint(x: 205, y: 40)] {
            #expect(BoardModel.dropTarget(at: p, frames: f, dragging: 1, actOf: actOf) == nil, "\(p)")
        }
        #expect(BoardModel.dropTarget(at: CGPoint(x: 5, y: 40), frames: f, dragging: 1, actOf: actOf) != nil)
    }

    @Test func theSameFlatGapIsAMoveWhenItCrossesAnActHeading() {
        let actOf = [0, 0, 0, 0, 1, 1]
        // 3 -> in front of 4 joins the second act: a move; 4 -> behind 3 joins the first: a move.
        #expect(BoardModel.isMove(.before(4), from: 3, actOf: actOf))
        #expect(BoardModel.isMove(.after(3), from: 4, actOf: actOf))
        // Inside an act the neighbouring gaps change nothing.
        #expect(!BoardModel.isMove(.before(3), from: 2, actOf: actOf))
        #expect(!BoardModel.isMove(.after(2), from: 3, actOf: actOf))
    }

    @Test func noFramesNoTarget() {
        #expect(BoardModel.dropTarget(at: .zero, frames: [], dragging: 0, actOf: []) == nil)
    }

    // MARK: Timeline

    @Test func timelineScenesAreAsLongAsTheirPages() {
        let a = analysis()
        let t = TimelineModel(a, lanes: .characters)
        #expect(t.lengths == a.scenes.map { max($0.eighths, 1) })
        #expect(t.starts == [0] + (1..<a.scenes.count).map { t.lengths[0..<$0].reduce(0, +) })
        #expect(t.total == t.lengths.reduce(0, +))
    }

    @Test func timelineActsSpanTheirScenes() {
        let a = analysis()
        let t = TimelineModel(a, lanes: .characters)
        #expect(t.acts.map(\.title) == ["ACT ONE · The start.", "ACT TWO"])
        #expect(t.acts[0].start == 0)
        #expect(t.acts[0].length == t.lengths[0..<3].reduce(0, +))
        #expect(t.acts[1].start == t.acts[0].length)
        #expect(t.acts[0].length + t.acts[1].length == t.total)
    }

    @Test func characterLanesListWhoIsInWhichScene() {
        let t = TimelineModel(analysis(), lanes: .characters)
        #expect(t.lanes.map(\.label) == ["JULIE", "MARC"])
        #expect(t.lanes.map(\.sceneIndexes) == [[0, 1], [0, 3]])
        #expect(t.lanes.map(\.initials) == ["J", "M"])
    }

    @Test func locationAndColourLanes() {
        let a = analysis()
        #expect(TimelineModel(a, lanes: .locations).lanes.map(\.label) == ["Cafe", "Street", "Roof", "Cave"])
        let colours = TimelineModel(a, lanes: .colour).lanes
        #expect(colours.map(\.sceneIndexes) == [[0, 2, 4], [1, 3]])  // interior, exterior
        #expect(colours.flatMap(\.sceneIndexes).sorted() == [0, 1, 2, 3, 4])
    }

    @Test func playheadFollowsTheCaretInsideItsScene() throws {
        let text = Self.acts
        let a = analysis(text)
        let t = TimelineModel(a, lanes: .characters)
        let s1 = a.scenes[1]
        let atHeading = try #require(t.playhead(a, caret: s1.offset))
        #expect(atHeading == Double(t.starts[1]))
        let mid = try #require(t.playhead(a, caret: (s1.offset + s1.end) / 2))
        #expect(mid > Double(t.starts[1]) && mid < Double(t.starts[1] + t.lengths[1]))
        #expect(t.playhead(a, caret: 0) == nil)  // before the first scene
    }

    @Test func emptyScriptHasEmptyModels() {
        let a = analysis("")
        #expect(BoardModel.groups(a, by: .act).isEmpty)
        let t = TimelineModel(a, lanes: .characters)
        #expect(t.total == 0 && t.lanes.isEmpty && t.acts.isEmpty)
    }

    @Test func theGeneratedHundredTwentyPagesGroupEveryScene() throws {
        let a = ScriptAnalysis(text: try Fixture.text("generated-120pages"))
        for grouping in [BoardGrouping.act, .location] {
            let g = BoardModel.groups(a, by: grouping)
            #expect(g.flatMap(\.sceneIndexes).sorted() == Array(0..<a.scenes.count), "\(grouping)")
        }
        let t = TimelineModel(a, lanes: .characters)
        #expect(t.total == t.lengths.reduce(0, +))
        #expect(t.acts.reduce(0) { $0 + $1.length } == t.total)
    }
}
