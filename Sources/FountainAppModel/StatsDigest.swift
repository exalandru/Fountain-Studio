import FountainCore
import Foundation

/// Everything the inspector's Stats tab shows, derived from the Core statistics (production pagination) and the outline:
/// never estimated in a view. Computed with the analysis, off the main actor.
public struct StatsDigest: Sendable, Equatable {
    /// One part of a split bar.
    public struct Segment: Sendable, Equatable {
        public var kind: SceneColourKind
        public var count: Int
    }

    /// One scene of the length chart.
    public struct Column: Sendable, Equatable {
        public var sceneIndex: Int
        public var number: String
        public var title: String
        public var eighths: Int
        /// "3/8", "1 2/8".
        public var length: String
        public var colour: SceneColourKind
        public var offset: Int
    }

    /// The columns between two act / section headings.
    public struct Act: Sendable, Equatable {
        /// The section title; nil for scenes before the first section.
        public var label: String?
        public var columns: [Column]
    }

    /// One character of the ranking.
    public struct Cast: Sendable, Equatable, Identifiable {
        public var name: String
        public var lines: Int
        public var words: Int
        public var scenes: Int
        public var firstOffset: Int
        public var id: String { name }
    }

    public var pages = 0
    public var minutes = 0
    public var scenes = 0
    public var words = 0
    public var characters = 0
    public var locations = 0
    public var dialogueLines = 0
    /// "3/8": the mean scene length rounded to an eighth.
    public var averageScene = ""
    public var minutesPerPage = 1.0
    /// Whole percentages that add up to 100 (both 0 when the script has no action and no dialogue).
    public var actionPercent = 0
    public var dialoguePercent = 0
    public var intExt: [Segment] = []
    public var timeOfDay: [Segment] = []
    public var acts: [Act] = []
    public var longest = ""
    public var maxEighths = 1
    /// Ranked by dialogue lines, then by name.
    public var cast: [Cast] = []

    public init() {}

    public var sceneCount: Int { acts.reduce(0) { $0 + $1.columns.count } }
    /// The acts carry labels: the chart separates and labels them.
    public var hasActs: Bool { acts.contains { $0.label != nil } }

    init(statistics st: ScreenplayStatistics, scenes rows: [OutlineScene], items: [OutlineItem], characters outline: [OutlineCharacter]) {
        pages = st.pageCount
        minutes = Int(st.estimatedMinutes.rounded())
        scenes = st.sceneCount
        words = st.wordCount
        characters = st.characterCount
        locations = st.locationCount
        dialogueLines = st.dialogueLineCount
        minutesPerPage = st.minutesPerPage
        averageScene = ScriptAnalysis.eighthsLabel(max(1, Int(st.averageSceneEighths.rounded())))
        if st.actionLines + st.dialogueLines > 0 {
            actionPercent = Int(st.actionPercent.rounded())
            dialoguePercent = 100 - actionPercent
        }
        intExt = [
            Segment(kind: .interior, count: st.intExt.int), Segment(kind: .exterior, count: st.intExt.ext),
            Segment(kind: .mixed, count: st.intExt.mixed), Segment(kind: .other, count: st.intExt.other),
        ]
        timeOfDay = [
            Segment(kind: .day, count: st.timeOfDay.day), Segment(kind: .night, count: st.timeOfDay.night),
            Segment(kind: .other, count: st.timeOfDay.other),
        ]
        maxEighths = max(1, rows.map(\.eighths).max() ?? 1)
        longest = ScriptAnalysis.eighthsLabel(maxEighths)

        func column(_ s: OutlineScene) -> Column {
            Column(sceneIndex: s.index, number: s.number, title: s.title, eighths: s.eighths, length: s.length, colour: s.colour, offset: s.offset)
        }
        // Acts: the shallowest section level splits the scenes; scenes before the first heading form an unlabelled group.
        let sectionDepths = items.compactMap { item -> Int? in if case .section(let s) = item { return s.depth }; return nil }
        let actDepth = sectionDepths.min()
        var groups: [Act] = []
        var current: Act?
        for item in items {
            switch item {
            case .section(let s):
                guard s.depth == actDepth else { continue }
                if let c = current, !c.columns.isEmpty { groups.append(c) }
                current = Act(label: s.title, columns: [])
            case .scene(let s):
                if current == nil { current = Act(label: nil, columns: []) }
                current?.columns.append(column(s))
            }
        }
        if let c = current, !c.columns.isEmpty { groups.append(c) }
        acts = groups

        let first = Dictionary(outline.map { ($0.name, $0.firstOffset) }, uniquingKeysWith: { a, _ in a })
        cast = st.characters.map {
            Cast(name: $0.name, lines: $0.lines, words: $0.words, scenes: $0.scenes, firstOffset: first[$0.name] ?? 0)
        }.sorted { $0.lines != $1.lines ? $0.lines > $1.lines : ($0.alphabetical($1)) }
    }
}

private extension StatsDigest.Cast {
    /// Equal lines: alphabetical, so the order never flickers between two analyses.
    func alphabetical(_ other: StatsDigest.Cast) -> Bool { name.localizedStandardCompare(other.name) == .orderedAscending }
}
