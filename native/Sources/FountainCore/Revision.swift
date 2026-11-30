import Foundation

// Port of src/shared/revision/index.ts: production revisions (what changed since the locked
// draft) and how a locked screenplay is numbered.

public enum RevisionColour: String, Sendable, CaseIterable {
    case white, blue, pink, yellow, green, goldenrod, buff, salmon, cherry
}

/// `REVISION_COLOURS`, in the order productions issue them.
public let revisionColours: [RevisionColour] = RevisionColour.allCases

/// `isRevisionColour`.
public func isRevisionColour(_ value: String?) -> Bool {
    guard let value else { return false }
    return RevisionColour.allCases.contains { exactlyEqual($0.rawValue, value) }
}

extension RevisionColour {
    /// `REVISION_PAPER`: the paper tint (`#rrggbb`).
    public var paper: String {
        switch self {
        case .white: return "#ffffff"
        case .blue: return "#cfe0f5"
        case .pink: return "#f9d7e3"
        case .yellow: return "#fbf3c2"
        case .green: return "#d6ecd8"
        case .goldenrod: return "#f2dfa4"
        case .buff: return "#f3e4cf"
        case .salmon: return "#fbdcd2"
        case .cherry: return "#f4c9d1"
        }
    }

    /// The next colour to issue; past the last one the cycle returns to blue, never to white.
    public var next: RevisionColour {
        let all = RevisionColour.allCases
        let i = all.firstIndex(of: self)! + 1
        return i < all.count ? all[i] : .blue
    }
}

// MARK: What changed

/// Lines of the current version (1-based) that differ from the locked draft; a deletion marks the
/// line it closed onto.
public func revisedLines(baseline: String, current: String) -> Set<Int> {
    var marked = Set<Int>()
    var lastAfter = 0
    for line in diffLines(baseline, current).lines {
        if line.kind == .added, let after = line.afterLine {
            marked.insert(after)
            lastAfter = after
            continue
        }
        if line.kind == .removed {
            marked.insert(lastAfter + 1)
            continue
        }
        if let after = line.afterLine { lastAfter = after }
    }
    return marked
}

/// Where each line of the locked draft sits in the current version (keyed by 1-based baseline
/// line; a deleted line maps to the position it collapsed onto).
public func alignLines(baseline: String, current: String) -> [Int: Int] {
    var alignment: [Int: Int] = [:]
    if baseline.utf16.isEmpty { return alignment }

    var lastAfter = 0
    for line in diffLines(baseline, current).lines {
        if line.kind == .added {
            if let after = line.afterLine { lastAfter = after }
            continue
        }
        guard let before = line.beforeLine else { continue }
        if line.kind == .equal, let after = line.afterLine {
            alignment[before] = after
            lastAfter = after
            continue
        }
        alignment[before] = lastAfter + 1
    }
    return alignment
}

/// Indexes into `elements` of every element holding at least one revised line.
public func revisedElements(_ elements: [Element], lines: Set<Int>) -> Set<Int> {
    var revised = Set<Int>()
    if lines.isEmpty { return revised }
    for (index, element) in elements.enumerated() {
        let first = element.line + 1  // `Element.line` is 0-based; the diff counts from 1
        let last = first + max(1, element.lineCount) - 1
        var line = first
        while line <= last {
            if lines.contains(line) {
                revised.insert(index)
                break
            }
            line += 1
        }
    }
    return revised
}

// MARK: Scene numbering

/// Letters for inserted scenes and overflow pages, `I` and `O` left out.
private let sceneLetters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")

/// `A`, `B`, … `Z`, then `AA`, `BB`: doubling rather than counting past Z.
func sceneLetter(_ position: Int) -> String {
    let letter = sceneLetters[position % sceneLetters.count]
    let repeats = position / sceneLetters.count + 1
    return String(repeating: String(letter), count: repeats)
}

public enum SceneNumberingMode: String, Sendable {
    case lock
    case letters
}

/// The number each scene should carry. `lock` numbers 1…n; `letters` keeps every declared number
/// and names only the scenes without one.
public func sceneNumbering(_ scenes: [Scene], mode: SceneNumberingMode) -> [String] {
    if mode == .lock { return scenes.indices.map { String($0 + 1) } }

    var numbers = [String](repeating: "", count: scenes.count)
    var highest = 0.0
    for scene in scenes {
        guard let declared = scene.declaredNumber else { continue }
        let value = jsParseNumber(declared)
        if jsIsInteger(value) { highest = max(highest, value) }
    }

    var index = 0
    while index < scenes.count {
        let scene = scenes[index]
        if let declared = scene.declaredNumber {
            numbers[index] = declared
            index += 1
            continue
        }

        // A run of unnumbered scenes: they all hang off the next declared number.
        var end = index
        while end < scenes.count, scenes[end].declaredNumber == nil { end += 1 }
        let following = end < scenes.count ? scenes[end].declaredNumber : nil

        for position in index..<end {
            if let following {
                numbers[position] = sceneLetter(position - index) + following
            } else {
                highest += 1
                numbers[position] = jsNumberString(highest)
            }
        }
        index = end
    }
    return numbers
}

/// Replaces the `#…#` of a heading line, or appends one, keeping any trailing whitespace.
func numberedHeading(_ source: Units, number: String) -> Units {
    let n = source.count
    // /\s+#[^#\r\n]+#\s*$/ : the leftmost whitespace run followed by `#…#` and only whitespace.
    var i = 0
    while i < n {
        if !isJSSpace(source[i]) {
            i += 1
            continue
        }
        var run = i
        while run < n, isJSSpace(source[run]) { run += 1 }
        if run < n, source[run] == 0x23 {
            var q = run + 1
            while q < n, source[q] != 0x23, source[q] != 0x0D, source[q] != 0x0A { q += 1 }
            if q > run + 1, q < n, source[q] == 0x23, isBlankUnits(source, q + 1, n) {
                return Array(source[0..<i]) + units(" #\(number)#") + Array(source[(q + 1)...])
            }
        }
        i = run
    }
    var end = n
    while end > 0, isJSSpace(source[end - 1]) { end -= 1 }
    return Array(source[0..<end]) + units(" #\(number)#") + Array(source[end...])
}

/// Writes the numbering into the screenplay, as one edit per heading that changes. The numbers
/// live in the document (`#A2#`), so every other view follows.
public func planSceneNumbering(source: String, scenes: [Scene], mode: SceneNumberingMode)
    -> [TextEdit]
{
    let text = units(source)
    let numbers = sceneNumbering(scenes, mode: mode)
    var edits: [TextEdit] = []
    for (index, scene) in scenes.enumerated() {
        guard let heading = scene.elements.first else { continue }
        let number = numbers[index]
        if number.isEmpty { continue }
        let current = Array(text[heading.range.from..<heading.range.to])
        let next = numberedHeading(current, number: number)
        if next == current { continue }
        edits.append(
            TextEdit(range: heading.range.from..<heading.range.to, replacement: decode(next)))
    }
    return edits
}

// MARK: Page labels

/// A locked page's label: `12`, then `12A` and `12B` for what overflows it.
public func pageLabel(base: Int, overflow: Int) -> String {
    if overflow <= 0 { return String(base) }
    return String(base) + sceneLetter(overflow - 1)
}

// MARK: Locked pages

/// `lockedPageStarts` of `src/main/pdf/render.ts`: where each page of the locked draft begins, in lines of today's
/// screenplay (1-based). Nothing is stored at lock time: the locked draft is paginated again with the same options and
/// the diff moves its page starts onto the current text.
public func lockedPageStarts(baseline: String, current: String, options: PaginationOptions, includeNotes: Bool) -> [Int] {
    let parsed = parseScreenplay(baseline)
    let screenplay = includeNotes ? screenplayWithNotes(parsed) : parsed
    let pagination = paginateScreenplay(screenplay, options: options)
    let alignment = alignLines(baseline: baseline, current: current)
    return pagination.pages.map { page in
        let first = page.items.first(where: { $0.elementIndex != nil })
        let element = first?.elementIndex.map { screenplay.elements[$0] }
        // `Element.line` is 0-based; a locked start counts from 1.
        let line = (element?.line ?? 0) + 1
        return alignment[line] ?? line
    }
}

/// The paper colour of a revision as the editor draws its mark and its header: a strong version of the paper tint
/// (display only, the paper itself stays the theme's). `white` has none (nil: the ink colour).
public func revisionInkHex(_ colour: RevisionColour) -> String? {
    switch colour {
    case .white: return nil
    case .blue: return "#5eb8ff"
    case .pink: return "#f472b6"
    case .yellow: return "#e8c63a"
    case .green: return "#4ade80"
    case .goldenrod: return "#d4a017"
    case .buff: return "#c9a46a"
    case .salmon: return "#fa8072"
    case .cherry: return "#e0566e"
    }
}
