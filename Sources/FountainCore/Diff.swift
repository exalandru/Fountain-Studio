import Foundation

// Port of src/shared/diff/index.ts: line and scene comparison between two versions.
//
// Lines are compared by exact code units (JS `===`), never with Swift's canonical `==`: each
// distinct line text is interned to an integer once, and the alignment works on those integers.

public enum DiffKind: String, Sendable {
    case equal, added, removed
}

public struct DiffLine: Sendable {
    public var kind: DiffKind
    public var text: String
    /// 1-based line number in the earlier version; nil on an added line.
    public var beforeLine: Int?
    /// 1-based line number in the later version; nil on a removed line.
    public var afterLine: Int?
}

public struct LineDiff: Sendable {
    public var lines: [DiffLine]
    public var added: Int
    public var removed: Int
    /// True when a region diverged past the alignment budget and was reported wholesale.
    public var coarse: Bool
}

/// Largest exact-alignment problem solved, in table cells.
private let cellBudget = 4_000_000

private struct Aligner {
    var a: [Int]
    var b: [Int]
    var aText: [String]
    var bText: [String]
    var blank: [Bool]  // per interned id: the line is whitespace only
    var out: [DiffLine] = []
    var coarse = false

    func equalLine(_ i: Int, _ j: Int) -> DiffLine {
        DiffLine(kind: .equal, text: aText[i], beforeLine: i + 1, afterLine: j + 1)
    }

    mutating func coarseRegion(_ aRange: Range<Int>, _ bRange: Range<Int>) {
        for i in aRange { out.append(DiffLine(kind: .removed, text: aText[i], beforeLine: i + 1)) }
        for j in bRange { out.append(DiffLine(kind: .added, text: bText[j], afterLine: j + 1)) }
    }

    /// Exact longest-common-subsequence alignment of `a[aRange]` and `b[bRange]`.
    mutating func alignExactly(_ aRange: Range<Int>, _ bRange: Range<Int>) {
        let n = aRange.count
        let m = bRange.count
        let width = m + 1
        var table = [UInt32](repeating: 0, count: (n + 1) * width)

        var i = n - 1
        while i >= 0 {
            var j = m - 1
            while j >= 0 {
                table[i * width + j] =
                    a[aRange.lowerBound + i] == b[bRange.lowerBound + j]
                    ? table[(i + 1) * width + j + 1] + 1
                    : max(table[(i + 1) * width + j], table[i * width + j + 1])
                j -= 1
            }
            i -= 1
        }

        i = 0
        var j = 0
        while i < n && j < m {
            let ai = aRange.lowerBound + i
            let bj = bRange.lowerBound + j
            if a[ai] == b[bj] {
                out.append(equalLine(ai, bj))
                i += 1
                j += 1
            } else if table[(i + 1) * width + j] >= table[i * width + j + 1] {
                out.append(DiffLine(kind: .removed, text: aText[ai], beforeLine: ai + 1))
                i += 1
            } else {
                out.append(DiffLine(kind: .added, text: bText[bj], afterLine: bj + 1))
                j += 1
            }
        }
        while i < n {
            let ai = aRange.lowerBound + i
            out.append(DiffLine(kind: .removed, text: aText[ai], beforeLine: ai + 1))
            i += 1
        }
        while j < m {
            let bj = bRange.lowerBound + j
            out.append(DiffLine(kind: .added, text: bText[bj], afterLine: bj + 1))
            j += 1
        }
    }

    /// Lines that occur exactly once on each side, common to both, as an increasing run.
    func uniqueCommonAnchors() -> [(a: Int, b: Int)] {
        var aCounts: [Int: Int] = [:]
        for id in a { aCounts[id, default: 0] += 1 }
        var bCounts: [Int: Int] = [:]
        for id in b { bCounts[id, default: 0] += 1 }
        var bIndex: [Int: Int] = [:]
        for (j, id) in b.enumerated() where bCounts[id] == 1 { bIndex[id] = j }

        var anchors: [(a: Int, b: Int)] = []
        var lastB = -1
        for (i, id) in a.enumerated() {
            if aCounts[id] != 1 { continue }
            guard let j = bIndex[id], j > lastB else { continue }
            // Blank lines are common and carry no signal.
            if blank[id] { continue }
            anchors.append((i, j))
            lastB = j
        }
        return anchors
    }

    mutating func alignBounded(_ aRange: Range<Int>, _ bRange: Range<Int>) {
        if aRange.isEmpty && bRange.isEmpty { return }
        if aRange.isEmpty || bRange.isEmpty {
            coarseRegion(aRange, bRange)
            return
        }
        if aRange.count * bRange.count <= cellBudget {
            alignExactly(aRange, bRange)
            return
        }
        coarse = true
        coarseRegion(aRange, bRange)
    }

    /// Aligns a region (the whole of `a`/`b` between the trimmed prefix and suffix), splitting on
    /// unique common lines first when it is over budget. Anchoring happens at most once.
    mutating func alignRegion(_ aRange: Range<Int>, _ bRange: Range<Int>) {
        if aRange.count * bRange.count <= cellBudget {
            alignBounded(aRange, bRange)
            return
        }
        // The anchors are searched inside the region only.
        let sub = Aligner(
            a: Array(a[aRange]), b: Array(b[bRange]), aText: [], bText: [], blank: blank)
        let anchors = sub.uniqueCommonAnchors()
        if anchors.isEmpty {
            alignBounded(aRange, bRange)
            return
        }

        var aCursor = aRange.lowerBound
        var bCursor = bRange.lowerBound
        for anchor in anchors {
            let ai = aRange.lowerBound + anchor.a
            let bj = bRange.lowerBound + anchor.b
            alignBounded(aCursor..<ai, bCursor..<bj)
            out.append(equalLine(ai, bj))
            aCursor = ai + 1
            bCursor = bj + 1
        }
        alignBounded(aCursor..<aRange.upperBound, bCursor..<bRange.upperBound)
    }
}

/// Compares two documents line by line (`diffLines`). The common prefix and suffix are taken out
/// first, so the everyday case (one rewritten scene) is a few dozen lines of real work.
public func diffLines(_ before: String, _ after: String) -> LineDiff {
    // An empty document has no lines at all (`splitLines` reports one empty line for it).
    func rawLines(_ text: String) -> [String] {
        text.utf16.isEmpty ? [] : splitLines(text).map(\.raw)
    }
    let aText = rawLines(before)
    let bText = rawLines(after)

    var interned: [ExactString: Int] = [:]
    var blank: [Bool] = []
    func intern(_ text: String) -> Int {
        let key = ExactString(value: text)
        if let id = interned[key] { return id }
        let id = blank.count
        interned[key] = id
        blank.append(jsTrim(units(text)).isEmpty)
        return id
    }
    let a = aText.map(intern)
    let b = bText.map(intern)

    var prefix = 0
    while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < a.count - prefix, suffix < b.count - prefix,
        a[a.count - 1 - suffix] == b[b.count - 1 - suffix]
    {
        suffix += 1
    }

    var aligner = Aligner(a: a, b: b, aText: aText, bText: bText, blank: blank)
    for i in 0..<prefix { aligner.out.append(aligner.equalLine(i, i)) }
    aligner.alignRegion(prefix..<(a.count - suffix), prefix..<(b.count - suffix))
    for i in 0..<suffix {
        let ai = a.count - suffix + i
        let bi = b.count - suffix + i
        aligner.out.append(aligner.equalLine(ai, bi))
    }

    var added = 0
    var removed = 0
    for line in aligner.out {
        if line.kind == .added {
            added += 1
        } else if line.kind == .removed {
            removed += 1
        }
    }
    return LineDiff(lines: aligner.out, added: added, removed: removed, coarse: aligner.coarse)
}

public struct DiffHunk: Sendable {
    public var lines: [DiffLine]
    /// Lines of unchanged text skipped since the previous hunk.
    public var skippedBefore: Int
}

/// Keeps only the changed lines and `context` lines around them.
public func collapseToHunks(_ lines: [DiffLine], context: Int = 3) -> [DiffHunk] {
    var keep = [Bool](repeating: false, count: lines.count)
    for i in lines.indices where lines[i].kind != .equal {
        let from = max(0, i - context)
        let to = min(lines.count - 1, i + context)
        if from <= to { for j in from...to { keep[j] = true } }
    }

    var hunks: [DiffHunk] = []
    var current: [DiffLine] = []
    var skipped = 0
    var pendingSkip = 0
    for i in lines.indices {
        if keep[i] {
            if current.isEmpty { skipped = pendingSkip }
            pendingSkip = 0
            current.append(lines[i])
            continue
        }
        if !current.isEmpty {
            hunks.append(DiffHunk(lines: current, skippedBefore: skipped))
            current = []
        }
        pendingSkip += 1
    }
    if !current.isEmpty { hunks.append(DiffHunk(lines: current, skippedBefore: skipped)) }
    return hunks
}

public enum SceneChangeKind: String, Sendable {
    case added, removed, modified, moved
}

public struct SceneChange: Sendable {
    public var kind: SceneChangeKind
    /// Scene number in whichever version the scene exists.
    public var number: String
    public var heading: String
    /// 1-based position before; nil on an added scene.
    public var beforeIndex: Int?
    /// 1-based position after; nil on a removed scene.
    public var afterIndex: Int?
}

/// A scene's content, independent of position and of surrounding whitespace.
private func bodySignature(_ scene: Scene) -> Units {
    var out = Units()
    for (i, element) in scene.elements.enumerated() {
        if i > 0 { out.append(0x01) }
        out.append(contentsOf: element.kind.rawValue.utf16)
        out.append(0x00)
        out.append(contentsOf: element.text.utf16)
    }
    return out
}

/// Compares two versions scene by scene. `Scene.id` derives from the heading alone, so a
/// rewritten body keeps its identity while a retitled scene is a removal plus an addition.
public func diffScenes(before: Screenplay, after: Screenplay) -> [SceneChange] {
    var beforeById: [ExactString: Scene] = [:]
    for scene in before.scenes { beforeById[ExactString(value: scene.id)] = scene }
    let afterIds = Set(after.scenes.map { ExactString(value: $0.id) })
    var changes: [SceneChange] = []

    for scene in after.scenes {
        guard let previous = beforeById[ExactString(value: scene.id)] else {
            changes.append(
                SceneChange(
                    kind: .added, number: scene.number, heading: scene.heading,
                    beforeIndex: nil, afterIndex: scene.index))
            continue
        }
        // A scene that both moved and changed is reported as modified.
        if bodySignature(previous) != bodySignature(scene) {
            changes.append(
                SceneChange(
                    kind: .modified, number: scene.number, heading: scene.heading,
                    beforeIndex: previous.index, afterIndex: scene.index))
        } else if previous.index != scene.index {
            changes.append(
                SceneChange(
                    kind: .moved, number: scene.number, heading: scene.heading,
                    beforeIndex: previous.index, afterIndex: scene.index))
        }
    }

    for scene in before.scenes where !afterIds.contains(ExactString(value: scene.id)) {
        changes.append(
            SceneChange(
                kind: .removed, number: scene.number, heading: scene.heading,
                beforeIndex: scene.index, afterIndex: nil))
    }
    return changes
}
