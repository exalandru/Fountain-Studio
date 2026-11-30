import Foundation

// Port of src/shared/pagination/index.ts.
//
// Both entry points work on an already parsed `Screenplay` (its `elements` and `scenes`): nothing
// is lexed or parsed here, so the editor (Step 3) and the PDF renderer (Step 8) can paginate the
// document they already hold. Integer monospace arithmetic only, as in the TS.

/// 11in paper minus 1in top/bottom margins at the preview's 16px line height.
public let previewLinesPerPage = 54

public enum PageFormat: String, Sendable, CaseIterable {
    case letter
    case a4

    /// `PAGE_LINES`.
    public var linesPerPage: Int {
        switch self {
        case .letter: return previewLinesPerPage
        case .a4: return 58
        }
    }
}

/// Column width of each element kind in 12 pt Courier; 61 for the kinds the table leaves out.
///
/// Q-width60 (owner decision D17, 2026-11-29, intentional divergence from the TS, which has 61 for
/// these five): action, scene headings, centered text, sections and synopses print 60 characters
/// wide (6 in at 10 characters per inch).
func pageWidth(_ kind: ElementKind) -> Int {
    switch kind {
    case .character: return 38
    case .dialogue, .lyrics: return 35
    case .parenthetical: return 26
    case .transition: return 16
    case .action, .sceneHeading, .centered, .section, .synopsis: return 60
    default: return 61
    }
}

/// The text of an element as it is printed: emphasis resolved (`Element.inline`).
func printedText(_ element: Element) -> String {
    if element.inline.isEmpty { return element.text }
    var out = ""
    for span in element.inline { out += span.text }
    return out
}

/// `text.split('\n')`: only LF separates (a Swift `Character` would glue CR LF together).
func splitOnLF(_ text: String) -> [String] {
    if !text.utf8.contains(0x0A) { return [text] }
    var parts: [String] = []
    var current = String.UnicodeScalarView()
    for s in text.unicodeScalars {
        if s == "\n" {
            parts.append(String(current))
            current = String.UnicodeScalarView()
        } else {
            current.append(s)
        }
    }
    parts.append(String(current))
    return parts
}

private func isSpaceScalar(_ s: Unicode.Scalar) -> Bool {
    s.value <= 0xFFFF && isJSSpace(UInt16(s.value))
}

private func trimmedEnd(_ s: ArraySlice<Unicode.Scalar>) -> String {
    var end = s.endIndex
    while end > s.startIndex, isSpaceScalar(s[end - 1]) { end -= 1 }
    var v = String.UnicodeScalarView()
    v.append(contentsOf: s[s.startIndex..<end])
    return String(v)
}

/// Estimated paper lines occupied by one element in the live preview.
public func estimateElementLines(_ element: Element) -> Int {
    let width = pageWidth(element.kind)
    var wrapped = 0
    for line in splitOnLF(printedText(element)) {
        let length = line.unicodeScalars.count  // `Array.from(value).length`: code points
        wrapped += max(1, (length + width - 1) / width)
    }
    let leading = [.dialogue, .parenthetical].contains(element.kind) ? 0 : 1
    return wrapped + leading
}

// MARK: Live preview pagination

public struct PreviewPaginationOptions: Sendable {
    public var includeSections = false
    public var includeSynopses = false

    public init(includeSections: Bool = false, includeSynopses: Bool = false) {
        self.includeSections = includeSections
        self.includeSynopses = includeSynopses
    }
}

public struct PreviewPage: Sendable {
    public var index: Int
    public var range: SourceRange
    /// Indexes into the screenplay's `elements`.
    public var elementIndexes: [Int]
    public var estimatedLines: Int
}

/// Groups complete elements into approximate pages (`paginatePreview`).
public func paginatePreview(
    _ elements: [Element], options: PreviewPaginationOptions = PreviewPaginationOptions()
) -> [PreviewPage] {
    var pages: [PreviewPage] = []
    var indexes: [Int] = []
    var estimatedLines = 0
    var from = 0
    var to = 0

    func isIncluded(_ element: Element) -> Bool {
        switch element.kind {
        case .note, .boneyard, .pageBreak: return false
        case .section: return options.includeSections
        case .synopsis: return options.includeSynopses
        default: return true
        }
    }

    func flush(_ nextFrom: Int? = nil) {
        if indexes.isEmpty && !pages.isEmpty {
            from = nextFrom ?? from
            return
        }
        pages.append(
            PreviewPage(
                index: pages.count, range: SourceRange(from: from, to: max(from, to)),
                elementIndexes: indexes, estimatedLines: estimatedLines))
        indexes = []
        estimatedLines = 0
        from = nextFrom ?? to
    }

    for (index, element) in elements.enumerated() {
        if element.kind == .pageBreak {
            to = element.range.from
            flush(element.range.to)
            continue
        }
        if !isIncluded(element) { continue }

        let lines = estimateElementLines(element)
        if !indexes.isEmpty && estimatedLines + lines > previewLinesPerPage {
            flush(element.range.from)
        }
        if indexes.isEmpty { from = element.range.from }
        indexes.append(index)
        estimatedLines += lines
        to = element.range.to
    }

    if !indexes.isEmpty || pages.isEmpty { flush() }
    return pages
}

// MARK: Production pagination

public enum PageItemKind: String, Sendable {
    case sceneHeading = "scene_heading"
    case action
    case character
    case dialogue
    case parenthetical
    case lyrics
    case transition
    case centered
    case pageBreak = "page_break"
    case section
    case synopsis
    case note
    case boneyard
    /// The `(MORE)` marker closing a page that splits a speech.
    case more
    /// The `NAME (CONT'D)` cue opening the next page.
    case continued

    init(_ kind: ElementKind) { self = PageItemKind(rawValue: kind.rawValue)! }
}

public struct PaginationItem: Sendable {
    public var kind: PageItemKind
    public var text: String
    public var lines: [String]
    /// Index into `Screenplay.elements`; nil for continuation markers.
    public var elementIndex: Int?
    public var range: SourceRange?
    public var sceneIndex: Int?
    /// Blank screenplay lines inserted before this item.
    public var leadingLines: Int
}

public struct ScreenplayPage: Sendable {
    public var index: Int
    public var items: [PaginationItem]
    public var usedLines: Int
    public var range: SourceRange
    public var elementIndexes: [Int]
    /// The label a reader sees: `12`, or `12A` for a page that overflowed a locked one.
    public var number: String
    /// Index of the locked page this one opens, nil for a page that overflowed.
    public var lockIndex: Int?
}

public struct PaginationResult: Sendable {
    public var format: PageFormat
    public var linesPerPage: Int
    public var pages: [ScreenplayPage]
    /// Page index for each scene index (stats and the timeline).
    public var scenePages: [Int]
}

public struct PaginationOptions: Sendable {
    public var format: PageFormat
    public var includeSections: Bool
    public var includeSynopses: Bool
    public var includeNotes: Bool
    /// Source lines (1-based) that must each open a page, in document order.
    public var lockedPageStarts: [Int]
    /// Width of a grapheme in cells; nil = one cell each (see `CellWidth`).
    public var cellWidth: CellWidth?

    public init(
        format: PageFormat = .a4, includeSections: Bool = false, includeSynopses: Bool = false,
        includeNotes: Bool = false, lockedPageStarts: [Int] = [], cellWidth: CellWidth? = nil
    ) {
        self.cellWidth = cellWidth
        self.format = format
        self.includeSections = includeSections
        self.includeSynopses = includeSynopses
        self.includeNotes = includeNotes
        self.lockedPageStarts = lockedPageStarts
    }
}

/// Width of one grapheme in Courier cells (a printed column is `pageWidth` cells wide). The default,
/// used when no function is given, is one cell per grapheme. The editor supplies the advance that
/// CoreText gives the grapheme with the editor's font and its fallbacks, so that the paginator wraps
/// the way the typesetter that draws (and prints) the text does. Pure given the function.
public typealias CellWidth = @Sendable (Character) -> Double

/// A space the typesetter may break at (not the no-break spaces).
private func isBreakSpace(_ c: Character) -> Bool {
    for s in c.unicodeScalars {
        if !isSpaceScalar(s) { return false }
        if s.value == 0x00A0 || s.value == 0x2007 || s.value == 0x202F { return false }
    }
    return true
}

/// Ideographs, kana, full-width forms and emoji: a line may break between them and their neighbours
/// (UAX #14 class ID).
private func breaksAround(_ c: Character) -> Bool {
    guard let first = c.unicodeScalars.first else { return false }
    let v = first.value
    if first.properties.isEmojiPresentation || (v >= 0x1F000 && first.properties.isEmoji) { return true }
    switch v {
    case 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
        0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F200...0x1F2FF,
        0x20000...0x3FFFF:
        return true
    default: return false
    }
}

/// French typography (print fix B): a plain space before `?` `!` `:` `;` `»` and after `«` is not a line-break
/// opportunity, so the mark never starts a line alone. The characters stay what the author typed (I2); the editor shows
/// the same spaces as no-break spaces (display only) and the paginator treats them as such, so displayed = printed.
public func isFrenchGlueSpace(previous: Unicode.Scalar?, space: Unicode.Scalar, next: Unicode.Scalar?) -> Bool {
    guard space.value == 0x20 else { return false }
    if let previous, previous.value == 0xAB { return true }
    if let next {
        switch next.value {
        case 0x3F, 0x21, 0x3A, 0x3B, 0xBB: return true
        default: return false
        }
    }
    return false
}

/// The UTF-16 offsets in `text` of the spaces `isFrenchGlueSpace` holds together with a neighbour.
public func frenchGlueSpaceOffsets(_ text: some StringProtocol) -> [Int] {
    var out: [Int] = []
    var offset = 0
    var previous: Unicode.Scalar?
    let scalars = Array(text.unicodeScalars)
    for (i, s) in scalars.enumerated() {
        if s.value == 0x20, isFrenchGlueSpace(previous: previous, space: s, next: i + 1 < scalars.count ? scalars[i + 1] : nil) {
            out.append(offset)
        }
        previous = s
        offset += s.value > 0xFFFF ? 2 : 1
    }
    return out
}

/// `wrapLine`, following the typesetter (decision D18, Q-wrap-typesetter): the line is filled as far
/// as it fits, measured in cells per grapheme (trailing white space hangs and does not count); it
/// breaks at the last white space that fits (or between ideographs), and a word that does not fit on
/// a line of its own is cut by grapheme. The TS cut mid-word when the last space lay in the first 45 %
/// of the line (`boundary > width * 0.45`), and counted code points and UTF-16 units, not graphemes.
/// French punctuation spaces (`isFrenchGlueSpace`) are part of the word they glue.
func wrapLine(_ line: String, width: Int, cells: CellWidth? = nil) -> [String] {
    // At least one byte per grapheme: a line of `width` bytes or fewer cannot be longer.
    if cells == nil && line.utf8.count <= width { return [line] }
    let chars = Array(line)
    let n = chars.count
    if n == 0 { return [line] }
    let w: [Double] = cells.map { f in chars.map { f($0) } } ?? [Double](repeating: 1, count: n)
    let limit = Double(width) + 1e-4
    // A space the line may break at: a break space that French punctuation does not hold in place.
    let breakable: [Bool] = chars.indices.map { j in
        guard isBreakSpace(chars[j]) else { return false }
        guard chars[j] == " " else { return true }
        let prev = j > 0 ? chars[j - 1].unicodeScalars.last : nil
        let next = j + 1 < n ? chars[j + 1].unicodeScalars.first : nil
        return !isFrenchGlueSpace(previous: prev, space: " ", next: next)
    }

    var output: [String] = []
    var start = 0
    while true {
        var content = 0.0
        var pending = 0.0
        var lastBreak = -1
        var hardEnd = start
        var j = start
        while j < n {
            let c = chars[j]
            if breakable[j] {
                if j > start && !breakable[j - 1] { lastBreak = j }
                pending += w[j]
                j += 1
                continue
            }
            if j > start, !breakable[j - 1], breaksAround(c) || breaksAround(chars[j - 1]) { lastBreak = j }
            if content + pending + w[j] > limit { break }
            content += pending + w[j]
            pending = 0
            hardEnd = j + 1
            j += 1
        }
        if j >= n {
            output.append(String(chars[start..<n]))
            return output
        }
        let headEnd = lastBreak > start ? lastBreak : max(hardEnd, start + 1)
        var end = headEnd
        while end > start, breakable[end - 1] { end -= 1 }
        output.append(String(chars[start..<end]))
        start = headEnd
        while start < n, breakable[start] { start += 1 }
        if start >= n { return output }
    }
}

/// Wrapped lines per source line of the element (what `wrapElement` flattens).
public func wrappedLineCounts(_ element: Element, cellWidth: CellWidth? = nil) -> [Int] {
    let width = pageWidth(element.kind)
    return splitOnLF(printedText(element)).map { wrapLine($0, width: width, cells: cellWidth).count }
}

public func wrapElement(_ element: Element, cellWidth: CellWidth? = nil) -> [String] {
    let width = pageWidth(element.kind)
    return splitOnLF(printedText(element)).flatMap { wrapLine($0, width: width, cells: cellWidth) }
}

/// Turns locked page starts (source lines) into the elements that must open a page: the first
/// element at or after the line; of two starts landing on one element, only the first keeps it.
func resolveAnchors(_ elements: [Element], starts: [Int]) -> [Int: Int] {
    var anchors: [Int: Int] = [:]
    if starts.isEmpty { return anchors }

    var taken = Set<Int>()
    var search = 0
    for (lockIndex, start) in starts.enumerated() {
        let target = start - 1  // `Element.line` is 0-based
        while search < elements.count, elements[search].line < target { search += 1 }
        if search >= elements.count { continue }
        if taken.contains(search) { continue }
        taken.insert(search)
        anchors[search] = lockIndex
    }
    return anchors
}

private func labelPages(_ pages: inout [ScreenplayPage], lockedCount: Int) {
    var lastLocked = -1
    for (index, page) in pages.enumerated() where page.lockIndex != nil { lastLocked = index }
    var base = 0
    var overflow = 0
    var sequential = lockedCount

    for index in pages.indices {
        if let lock = pages[index].lockIndex {
            base = lock + 1
            overflow = 0
            pages[index].number = String(base)
            continue
        }
        if base == 0 {
            pages[index].number = String(index + 1)
            continue
        }
        if index > lastLocked {
            sequential += 1
            pages[index].number = String(sequential)
            continue
        }
        overflow += 1
        pages[index].number = pageLabel(base: base, overflow: overflow)
    }
}

/// Production pagination shared by preview, PDF and statistics, from an already parsed
/// screenplay.
public func paginateScreenplay(
    _ screenplay: Screenplay, options: PaginationOptions = PaginationOptions()
) -> PaginationResult {
    paginateScreenplay(elements: screenplay.elements, scenes: screenplay.scenes, options: options)
}

public func paginateScreenplay(
    elements: [Element], scenes: [Scene], options: PaginationOptions = PaginationOptions()
) -> PaginationResult {
    let format = options.format
    let linesPerPage = format.linesPerPage
    var pages: [ScreenplayPage] = []
    var items: [PaginationItem] = []
    var usedLines = 0

    var sceneByElement: [ExactString: Int] = [:]
    for (sceneIndex, scene) in scenes.enumerated() {
        for element in scene.elements { sceneByElement[ExactString(value: element.id)] = sceneIndex }
    }

    let anchors = resolveAnchors(elements, starts: options.lockedPageStarts)
    var currentLock: Int?

    func included(_ element: Element) -> Bool {
        switch element.kind {
        case .boneyard, .pageBreak: return false
        case .note: return options.includeNotes
        case .section: return options.includeSections
        case .synopsis: return options.includeSynopses
        default: return true
        }
    }

    func flush() {
        if items.isEmpty { return }
        var indexes: [Int] = []
        var seen = Set<Int>()
        var firstRange: SourceRange?
        var lastRange: SourceRange?
        for item in items {
            guard let range = item.range, let elementIndex = item.elementIndex else { continue }
            if firstRange == nil { firstRange = range }
            lastRange = range
            if seen.insert(elementIndex).inserted { indexes.append(elementIndex) }
        }
        pages.append(
            ScreenplayPage(
                index: pages.count, items: items, usedLines: usedLines,
                range: SourceRange(
                    from: firstRange?.from ?? 0, to: lastRange?.to ?? firstRange?.from ?? 0),
                elementIndexes: indexes, number: "", lockIndex: currentLock))
        items = []
        usedLines = 0
        currentLock = nil
    }

    func remaining() -> Int { linesPerPage - usedLines }
    func ensure(_ required: Int) {
        if !items.isEmpty && required > remaining() { flush() }
    }
    func add(
        _ kind: PageItemKind, _ text: String, _ lines: [String], _ elementIndex: Int?,
        _ range: SourceRange?, _ sceneIndex: Int?, _ leadingLines: Int = 0
    ) {
        let leading = items.isEmpty ? 0 : leadingLines
        items.append(
            PaginationItem(
                kind: kind, text: text, lines: lines, elementIndex: elementIndex, range: range,
                sceneIndex: sceneIndex, leadingLines: leading))
        usedLines += leading + lines.count
    }

    for index in elements.indices {
        let element = elements[index]

        if element.kind == .pageBreak {
            flush()
            continue
        }
        if !included(element) { continue }

        if let anchor = anchors[index] {
            flush()
            currentLock = anchor
        }

        let sceneIndex = sceneByElement[ExactString(value: element.id)]
        let lines = wrapElement(element, cellWidth: options.cellWidth)
        let leading = [.dialogue, .parenthetical].contains(element.kind) ? 0 : 1

        if element.kind == .sceneHeading {
            // A scene heading keeps at least two rendered lines below it.
            ensure(leading + lines.count + 2)
            add(.sceneHeading, element.text, lines, index, element.range, sceneIndex, leading)
            continue
        }

        if element.kind == .character {
            let parenthetical =
                index + 1 < elements.count && elements[index + 1].kind == .parenthetical
                ? elements[index + 1] : nil
            let dialogueOffset = parenthetical != nil ? 2 : 1
            let hasDialogue =
                index + dialogueOffset < elements.count
                && elements[index + dialogueOffset].kind == .dialogue
            let required =
                leading + lines.count + (parenthetical.map { wrapElement($0, cellWidth: options.cellWidth).count } ?? 0)
                + (hasDialogue ? 1 : 0)
            ensure(required)
            add(.character, element.text, lines, index, element.range, sceneIndex, leading)
            continue
        }

        if element.kind == .parenthetical {
            let nextIsDialogue = index + 1 < elements.count && elements[index + 1].kind == .dialogue
            ensure(lines.count + (nextIsDialogue ? 1 : 0))
            add(.parenthetical, element.text, lines, index, element.range, sceneIndex)
            continue
        }

        if element.kind == .dialogue {
            var pending = lines
            var continued = false
            let speaker = element.speaker ?? "CHARACTER"

            while !pending.isEmpty {
                if continued && items.isEmpty {
                    let text = speaker + " (CONT'D)"
                    add(.continued, text, [text], nil, nil, sceneIndex)
                }
                let available = remaining()

                if pending.count <= available {
                    add(
                        .dialogue, pending.joined(separator: "\n"), pending, index, element.range,
                        sceneIndex)
                    pending = []
                } else if available >= 2 {
                    let fragment = Array(pending.prefix(available - 1))
                    pending.removeFirst(available - 1)
                    add(
                        .dialogue, fragment.joined(separator: "\n"), fragment, index,
                        element.range, sceneIndex)
                    add(.more, "(MORE)", ["(MORE)"], nil, nil, sceneIndex)
                    flush()
                    continued = true
                } else {
                    flush()
                    continued = true
                }
            }
            continue
        }

        // Long action and lyrics blocks may split without dialogue continuation markers.
        var pending = lines
        var first = true
        while !pending.isEmpty {
            let itemLeading = first ? leading : 0
            ensure(itemLeading + 1)
            let capacity = max(1, remaining() - (items.isEmpty ? 0 : itemLeading))
            let fragment = Array(pending.prefix(capacity))
            pending.removeFirst(min(capacity, pending.count))
            add(
                PageItemKind(element.kind), fragment.joined(separator: "\n"), fragment, index,
                element.range, sceneIndex, itemLeading)
            if !pending.isEmpty { flush() }
            first = false
        }
    }

    flush()
    if pages.isEmpty {
        pages.append(
            ScreenplayPage(
                index: 0, items: [], usedLines: 0, range: SourceRange(from: 0, to: 0),
                elementIndexes: [], number: "1", lockIndex: nil))
    }
    labelPages(&pages, lockedCount: anchors.count)

    var firstPage: [Int: Int] = [:]
    for page in pages {
        for item in page.items {
            if let s = item.sceneIndex, firstPage[s] == nil { firstPage[s] = page.index }
        }
    }
    let scenePages = scenes.indices.map { firstPage[$0] ?? 0 }

    return PaginationResult(
        format: format, linesPerPage: linesPerPage, pages: pages, scenePages: scenePages)
}
