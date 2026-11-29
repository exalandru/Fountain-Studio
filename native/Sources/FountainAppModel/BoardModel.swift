import CoreGraphics
import FountainCore
import Foundation

/// How the Board groups its cards (segmented control of the mockup).
public enum BoardGrouping: String, Sendable, CaseIterable {
    case act, location, character
    public var titleKey: String { "board.group.\(rawValue)" }
    /// Cards can be reordered only where the grouping is the text's own structure.
    public var allowsReorder: Bool { self == .act }
}

/// One block of cards. `sceneIndexes` index `ScriptAnalysis.scenes`.
public struct BoardGroup: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var synopsis: String
    public var sceneIndexes: [Int]
}

/// A card on screen, in the board's content coordinates, for drop resolution.
public struct DropFrame: Sendable, Equatable {
    public var scene: Int
    public var rect: CGRect
    public init(scene: Int, rect: CGRect) {
        self.scene = scene
        self.rect = rect
    }
}

/// Where the insertion bar is drawn: against which card, on which side.
public struct DropTarget: Sendable, Equatable {
    public var slot: SceneDropSlot
    public var frame: DropFrame
    public var side: Side
    public enum Side: Sendable { case leading, trailing }
}

/// Pure logic of the Board (I4: nothing here is stored; it is all derived from the analysis).
public enum BoardModel {
    /// Cards grouped by act (the text's own top-level sections), location or character. A scene appears in
    /// every character group it speaks in. `filter` keeps the scenes whose heading, synopsis, number or
    /// cast match (accents and case ignored).
    public static func groups(_ analysis: ScriptAnalysis, by grouping: BoardGrouping, filter: String = "") -> [BoardGroup] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        func keep(_ s: OutlineScene) -> Bool {
            if f.isEmpty { return true }
            let hay = s.heading + " " + s.synopsis + " " + s.number + " " + s.characters.map(\.name).joined(separator: " ")
            return foldedIncludes(hay, f)
        }
        let scenes = analysis.scenes
        var out: [BoardGroup] = []
        switch grouping {
        case .act:
            let actDepth = analysis.items.compactMap { item -> Int? in
                if case .section(let s) = item { return s.depth }
                return nil
            }.min()
            var current: BoardGroup?
            func flush() {
                if let g = current, !g.sceneIndexes.isEmpty || f.isEmpty { out.append(g) }
                current = nil
            }
            for item in analysis.items {
                switch item {
                case .section(let s) where s.depth == actDepth:
                    flush()
                    current = BoardGroup(id: "act-" + s.id, title: s.title, synopsis: s.synopsis, sceneIndexes: [])
                case .section:
                    break
                case .scene(let sc):
                    if current == nil { current = BoardGroup(id: "act-none", title: "", synopsis: "", sceneIndexes: []) }
                    if keep(sc) { current?.sceneIndexes.append(sc.index) }
                }
            }
            flush()
        case .location:
            var order: [String] = []
            var map: [String: [Int]] = [:]
            for sc in scenes where keep(sc) {
                if map[sc.title] == nil { order.append(sc.title) }
                map[sc.title, default: []].append(sc.index)
            }
            out = order.map { BoardGroup(id: "loc-" + $0, title: $0, synopsis: "", sceneIndexes: map[$0] ?? []) }
        case .character:
            var map: [String: [Int]] = [:]
            var order: [String] = []
            for sc in scenes where keep(sc) {
                for c in sc.characters {
                    if map[c.name] == nil { order.append(c.name) }
                    map[c.name, default: []].append(sc.index)
                }
            }
            // The cast with the most scenes first, ties in order of appearance (as the timeline's lanes).
            let ranked = order.enumerated().sorted { (map[$0.element]?.count ?? 0, $1.offset) > (map[$1.element]?.count ?? 0, $0.offset) }
            out = ranked.map { BoardGroup(id: "chr-" + $0.element, title: $0.element, synopsis: "", sceneIndexes: map[$0.element] ?? []) }
        }
        return out
    }

    /// Index of the act of every scene (`groups(.act)` without a filter), to tell a drop that stays in the
    /// act from one that crosses a heading.
    public static func actOfScene(_ analysis: ScriptAnalysis) -> [Int] {
        var act = [Int](repeating: 0, count: analysis.scenes.count)
        for (g, group) in groups(analysis, by: .act).enumerated() {
            for i in group.sceneIndexes { act[i] = g }
        }
        return act
    }

    /// Where a scene dragged from `from` would land when released at `point`, or nil when releasing there
    /// changes nothing. The nearest card centre says which card is meant, the side of the point which of
    /// its two gaps (Electron's `dropPointAt`); the slot is expressed against that card, which keeps "end
    /// of Act 1" apart from "start of Act 2". `actOf` is `actOfScene`.
    public static func dropTarget(at point: CGPoint, frames: [DropFrame], dragging from: Int, actOf: [Int]) -> DropTarget? {
        var best: DropFrame?
        var bestDistance = CGFloat.infinity
        for f in frames {
            let dx = point.x - f.rect.midX, dy = point.y - f.rect.midY
            let d = dx * dx + dy * dy
            if d < bestDistance { bestDistance = d; best = f }
        }
        guard let card = best else { return nil }
        let after = point.x > card.rect.midX
        let slot: SceneDropSlot = after ? .after(card.scene) : .before(card.scene)
        guard isMove(slot, from: from, actOf: actOf) else { return nil }
        return DropTarget(slot: slot, frame: card, side: after ? .trailing : .leading)
    }

    /// False for the gaps on either side of the dragged card, and for the neighbouring gap inside the same act.
    public static func isMove(_ slot: SceneDropSlot, from: Int, actOf: [Int]) -> Bool {
        func act(_ i: Int) -> Int { i >= 0 && i < actOf.count ? actOf[i] : -1 }
        switch slot {
        case .before(let i):
            if i == from { return false }
            if i == from + 1 && act(i) == act(from) { return false }
        case .after(let i):
            if i == from { return false }
            if i == from - 1 && act(i) == act(from) { return false }
        }
        return true
    }

    /// "INT · day" of a card's footer tag.
    public static func settingTag(_ s: OutlineScene) -> String {
        [s.intExtLabel, s.timeLabel.lowercased()].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
