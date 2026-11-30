import Foundation

/// Where the columns of the Stats tab's scene-length chart sit: one per scene, acts separated by a hairline. Pure, so the
/// drawing and the hit test of the view share one geometry (and a test can check it).
public enum StatsChartLayout {
    public struct Slot: Sendable, Equatable {
        public var x: Double
        public var width: Double
        /// Index of the act (group) the column belongs to.
        public var act: Int
    }

    public struct Result: Sendable, Equatable {
        public var slots: [Slot]
        /// x of each hairline between two acts.
        public var separators: [Double]
        /// Left edge and width of every act, for its label under the chart.
        public var actSpans: [(x: Double, width: Double)]

        public static func == (a: Result, b: Result) -> Bool {
            a.slots == b.slots && a.separators == b.separators
                && a.actSpans.count == b.actSpans.count && zip(a.actSpans, b.actSpans).allSatisfy { $0.x == $1.x && $0.width == $1.width }
        }
    }

    /// `.st-cols`: 2 pt inset, 3 pt between columns, 13 pt between acts (3 + a 1 pt hairline with 3 pt margins + 3). The gaps
    /// shrink when there are so many scenes that the columns would otherwise vanish.
    public static func layout(actSizes: [Int], width: Double) -> Result {
        let sizes = actSizes.filter { $0 > 0 }
        let count = sizes.reduce(0, +)
        guard count > 0, width > 4 else { return Result(slots: [], separators: [], actSpans: []) }
        let inset = 2.0
        let inner = width - 2 * inset
        let wantedGap = 3.0, wantedAct = 13.0
        let withinGaps = Double(count - sizes.count), actGaps = Double(max(0, sizes.count - 1))
        let wanted = withinGaps * wantedGap + actGaps * wantedAct
        // The gaps take at most a third of the width.
        let scale = wanted > 0 ? min(1, inner / 3 / wanted) : 1
        let gap = wantedGap * scale, actGap = wantedAct * scale
        let column = (inner - withinGaps * gap - actGaps * actGap) / Double(count)
        var slots: [Slot] = []
        var separators: [Double] = []
        var spans: [(x: Double, width: Double)] = []
        var x = inset
        for (act, size) in sizes.enumerated() {
            let start = x
            for i in 0..<size {
                slots.append(Slot(x: x, width: column, act: act))
                x += column + (i + 1 < size ? gap : 0)
            }
            spans.append((start, x - start))
            if act + 1 < sizes.count {
                separators.append(x + actGap / 2)
                x += actGap
            }
        }
        return Result(slots: slots, separators: separators, actSpans: spans)
    }

    /// The column under `x`, with half of the gaps around it counting as that column; nil outside the chart.
    public static func index(at x: Double, in slots: [Slot]) -> Int? {
        guard let first = slots.first, let last = slots.last, x >= first.x - 2, x <= last.x + last.width + 2 else { return nil }
        var lo = 0, hi = slots.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if slots[mid].x - 1 <= x { lo = mid } else { hi = mid - 1 }
        }
        // Between two acts the hairline belongs to neither column.
        let slot = slots[lo]
        if x > slot.x + slot.width + 1.5, lo + 1 < slots.count, slots[lo + 1].act != slot.act, x < slots[lo + 1].x - 1.5 { return nil }
        return lo
    }
}
