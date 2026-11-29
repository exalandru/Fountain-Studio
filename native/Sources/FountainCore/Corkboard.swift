import Foundation

// Port of src/shared/corkboard/index.ts: rewriting a screenplay from the corkboard.
//
// Invariant I4: a reorder is never a stored scene order. It is a description of text edits
// (`TextEdit`, UTF-16 offsets in the ORIGINAL text) that the caller applies to the .fountain text
// in one transaction (one undo step). `[TextEdit].applied(to:)` is the reference application.

/// A scene plus the blank lines that follow it: what moves as one piece.
public struct SceneBlock: Sendable, Equatable {
    public var from: Int
    public var to: Int
}

public struct SceneMovePlan: Sendable, Equatable {
    /// Edits in the coordinates of the original text, never overlapping, ascending.
    public var changes: [TextEdit]
    /// Where the moved heading starts once the edits are applied, for the caret.
    public var caret: Int
}

/// The document's own line ending: CRLF as soon as one CRLF is present.
private func lineEnding(_ source: Units) -> String {
    var i = 0
    while i + 1 < source.count {
        if source[i] == 0x0D && source[i + 1] == 0x0A { return "\r\n" }
        i += 1
    }
    return "\n"
}

private func isBlankChar(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0D || u == 0x0A }

/// Number of line breaks at the end of `text[0..<end]`, counting CRLF as one.
private func trailingBreaks(_ text: Units, end: Int) -> Int {
    var count = 0
    var index = end
    while index > 0 {
        let c = text[index - 1]
        if c == 0x0A {
            count += 1
            index -= (index >= 2 && text[index - 2] == 0x0D) ? 2 : 1
            continue
        }
        if c == 0x20 || c == 0x09 || c == 0x0D {
            index -= 1
            continue
        }
        break
    }
    return count
}

/// The movable block of every scene, in document order. A section heading between two scenes
/// stays outside every block.
public func sceneBlocks(source: String, scenes: [SourceRange]) -> [SceneBlock] {
    sceneBlocks(units(source), scenes)
}

func sceneBlocks(_ source: Units, _ scenes: [SourceRange]) -> [SceneBlock] {
    scenes.enumerated().map { index, scene in
        let limit = index + 1 < scenes.count ? scenes[index + 1].from : source.count
        var to = min(scene.to, limit)
        while to < limit, to < source.count, isBlankChar(source[to]) { to += 1 }
        return SceneBlock(from: scene.from, to: to)
    }
}

/// Moves a scene to a new position (`targetIndex` as `Array#splice` means it), as a pair of edits
/// on the original text. Nil when the indexes are out of range or the order would not change.
/// Declared scene numbers travel with the scene untouched.
public func planSceneMove(source: String, scenes: [SourceRange], from fromIndex: Int, to targetIndex: Int)
    -> SceneMovePlan?
{
    if fromIndex < 0 || fromIndex >= scenes.count { return nil }
    if targetIndex < 0 || targetIndex >= scenes.count { return nil }
    if fromIndex == targetIndex { return nil }

    let text = units(source)
    let blocks = sceneBlocks(text, scenes)
    let target = blocks[targetIndex]
    let insertAt = targetIndex > fromIndex ? target.to : target.from
    return planMove(text, blocks: blocks, from: fromIndex, insertAt: insertAt)
}

/// Where a dragged scene lands, in front of or behind a scene (indexes into the scene list).
/// Unlike a splice index this tells the two sides of a section heading apart: "after the last scene of
/// Act 1" and "before the first scene of Act 2" are the same gap in a flat list but different text
/// positions, and a scene dropped in front of the first scene of an act joins that act.
public enum SceneDropSlot: Sendable, Equatable {
    case before(Int)
    case after(Int)

    public var sceneIndex: Int {
        switch self {
        case .before(let i), .after(let i): return i
        }
    }
}

/// Moves a scene into a drop slot, as edits on the original text. Nil when the indexes are out of
/// range or the text would not change.
public func planSceneDrop(source: String, scenes: [SourceRange], from fromIndex: Int, slot: SceneDropSlot)
    -> SceneMovePlan?
{
    if fromIndex < 0 || fromIndex >= scenes.count { return nil }
    if slot.sceneIndex < 0 || slot.sceneIndex >= scenes.count { return nil }
    let text = units(source)
    let blocks = sceneBlocks(text, scenes)
    let anchor = blocks[slot.sceneIndex]
    let insertAt: Int
    switch slot {
    case .before: insertAt = anchor.from
    case .after: insertAt = anchor.to
    }
    return planMove(text, blocks: blocks, from: fromIndex, insertAt: insertAt)
}

private func planMove(_ text: Units, blocks: [SceneBlock], from fromIndex: Int, insertAt: Int) -> SceneMovePlan? {
    let moved = blocks[fromIndex]
    // Dropped on itself: inside the block, or against either of its edges.
    if insertAt >= moved.from && insertAt <= moved.to { return nil }

    let eol = lineEnding(text)
    // The scene without its trailing blank lines: the separator is rebuilt at the destination.
    var bodyEnd = moved.to
    while bodyEnd > moved.from, isBlankChar(text[bodyEnd - 1]) { bodyEnd -= 1 }
    let body = decode(text[moved.from..<bodyEnd])

    let breaksBefore = insertAt == 0 ? 2 : trailingBreaks(text, end: insertAt)
    let prefix = String(repeating: eol, count: max(0, 2 - breaksBefore))
    let suffix: String
    if insertAt >= text.count {
        suffix = trailingBreaks(text, end: text.count) > 0 ? eol : ""
    } else {
        suffix = eol + eol
    }

    let insert = prefix + body + suffix
    let prefixLength = prefix.utf16.count
    let removalLength = moved.to - moved.from
    let caret =
        insertAt > moved.to ? insertAt + prefixLength - removalLength : insertAt + prefixLength

    let removal = TextEdit(range: moved.from..<moved.to, replacement: "")
    let insertion = TextEdit(range: insertAt..<insertAt, replacement: insert)
    return SceneMovePlan(
        changes: insertAt < moved.from ? [insertion, removal] : [removal, insertion], caret: caret)
}

/// Convenience over a parsed screenplay.
public func planSceneMove(in screenplay: Screenplay, from fromIndex: Int, to targetIndex: Int)
    -> SceneMovePlan?
{
    planSceneMove(
        source: screenplay.source, scenes: screenplay.scenes.map(\.range), from: fromIndex,
        to: targetIndex)
}

/// Turns a drop gap (the index of the card the scene lands in front of; `count` is the end) into a
/// final position.
public func gapToTargetIndex(from fromIndex: Int, gap: Int) -> Int {
    gap > fromIndex ? gap - 1 : gap
}

public struct SynopsisTarget: Sendable {
    /// End of the scene's heading line, where a synopsis is inserted when there is none.
    public var headingTo: Int
    /// The existing `= …` element, when the scene has one.
    public var synopsis: SourceRange?

    public init(headingTo: Int, synopsis: SourceRange?) {
        self.headingTo = headingTo
        self.synopsis = synopsis
    }

    /// As the corkboard reads it: the heading's end and the scene's first synopsis element.
    public init(_ scene: Scene) {
        self.init(
            headingTo: scene.elements.first?.range.to ?? 0,
            synopsis: scene.elements.first { $0.kind == .synopsis }?.range)
    }
}

/// Writes a scene's synopsis as one edit; the text is flattened to one line, and emptying it
/// removes the line. Nil when nothing changes.
public func planSynopsisEdit(source: String, target: SynopsisTarget, text: String) -> TextEdit? {
    let sourceUnits = units(source)
    let eol = lineEnding(sourceUnits)

    // text.replace(/\s+/g, ' ').trim()
    var collapsed = Units()
    var inSpace = false
    for u in text.utf16 {
        if isJSSpace(u) {
            if !inSpace { collapsed.append(0x20) }
            inSpace = true
        } else {
            collapsed.append(u)
            inSpace = false
        }
    }
    let flattened = decode(jsTrim(collapsed))

    guard let existing = target.synopsis else {
        if flattened.isEmpty { return nil }
        return TextEdit(range: target.headingTo..<target.headingTo, replacement: eol + "= " + flattened)
    }

    let line = "= " + flattened
    if Array(sourceUnits[existing.from..<existing.to]) == units(line) { return nil }

    if flattened.isEmpty {
        // The line goes with its own break.
        var to = existing.to
        if to < sourceUnits.count, sourceUnits[to] == 0x0D { to += 1 }
        if to < sourceUnits.count, sourceUnits[to] == 0x0A { to += 1 }
        return TextEdit(range: existing.from..<to, replacement: "")
    }
    return TextEdit(range: existing.from..<existing.to, replacement: line)
}
