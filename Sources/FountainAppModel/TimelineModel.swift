import CoreGraphics
import FountainCore
import Foundation

/// What the timeline's rows show (segmented control of the mockup).
public enum TimelineLanes: String, Sendable, CaseIterable {
    case colour, characters, locations
    public var titleKey: String { "timeline.lanes.\(rawValue)" }
}

public struct TimelineLane: Sendable, Equatable, Identifiable {
    public enum Tone: Sendable, Equatable {
        /// A stable colour per name (avatar colour).
        case name(String)
        case scene(SceneColourKind)
    }
    public var id: String
    public var label: String
    /// Avatar initials, for the character lanes.
    public var initials: String?
    public var tone: Tone
    public var sceneIndexes: [Int]
}

public struct TimelineAct: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// Eighths from the start of the script.
    public var start: Int
    public var length: Int
}

/// Horizontal scenes sized by page length. All positions are in eighths of a page; the view multiplies by its scale.
public struct TimelineModel: Sendable, Equatable {
    public var starts: [Int] = []
    public var lengths: [Int] = []
    public var total = 0
    public var acts: [TimelineAct] = []
    public var lanes: [TimelineLane] = []
    /// Page numbers of the ruler, at the eighth where each page starts.
    public var pages: [(label: String, at: Int)] { (0..<((total + 7) / 8)).map { (String($0 + 1), $0 * 8) } }

    public static func == (a: Self, b: Self) -> Bool {
        a.starts == b.starts && a.lengths == b.lengths && a.acts == b.acts && a.lanes == b.lanes
    }

    public init() {}

    public init(_ analysis: ScriptAnalysis, lanes mode: TimelineLanes) {
        var at = 0
        for s in analysis.scenes {
            let e = max(s.eighths, 1)
            starts.append(at)
            lengths.append(e)
            at += e
        }
        total = at
        for (i, g) in BoardModel.groups(analysis, by: .act).enumerated() {
            guard let first = g.sceneIndexes.first, let last = g.sceneIndexes.last else { continue }
            let title = [g.title, g.synopsis].filter { !$0.isEmpty }.joined(separator: " · ")
            acts.append(TimelineAct(id: "\(i)-" + g.id, title: title, start: starts[first], length: starts[last] + lengths[last] - starts[first]))
        }
        switch mode {
        case .characters:
            lanes = BoardModel.groups(analysis, by: .character).map {
                TimelineLane(id: $0.id, label: $0.title, initials: Self.initials($0.title), tone: .name($0.title), sceneIndexes: $0.sceneIndexes)
            }
        case .locations:
            lanes = BoardModel.groups(analysis, by: .location).map {
                TimelineLane(id: $0.id, label: $0.title, initials: nil, tone: .name($0.title), sceneIndexes: $0.sceneIndexes)
            }
        case .colour:
            var order: [SceneColourKind] = []
            var map: [SceneColourKind: [Int]] = [:]
            for s in analysis.scenes {
                if map[s.colour] == nil { order.append(s.colour) }
                map[s.colour, default: []].append(s.index)
            }
            lanes = order.map {
                TimelineLane(id: "col-" + $0.rawValue, label: Loc.string("timeline.colour." + $0.rawValue), initials: nil, tone: .scene($0), sceneIndexes: map[$0] ?? [])
            }
        }
    }

    /// Avatar letters as the mockup draws them (`initials`): "THE TRAVELLER" gives "T".
    public static func initials(_ name: String) -> String {
        var n = name
        for p in ["THE ", "A "] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)) }
        return String(n.split(separator: " ").compactMap(\.first).prefix(2))
    }

    /// Position of the playhead in eighths: where the caret is inside its scene (the mockup puts it at 40 %
    /// of the scene; here it follows the caret's offset within the scene's text).
    public func playhead(_ analysis: ScriptAnalysis, caret: Int) -> Double? {
        guard let i = analysis.sceneIndex(at: caret), i < starts.count else { return nil }
        let s = analysis.scenes[i]
        let span = max(s.end - s.offset, 1)
        let fraction = min(max(Double(caret - s.offset) / Double(span), 0), 1)
        return Double(starts[i]) + fraction * Double(lengths[i])
    }
}
