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
func pageWidth(_ kind: ElementKind) -> Int {
    switch kind {
    case .character: return 38
    case .dialogue, .lyrics: return 35
    case .parenthetical: return 26
    case .transition: return 16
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
    let leading = [.dialogue, .parenthetical, .lyrics].contains(element.kind) ? 0 : 1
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

    public init(
        format: PageFormat = .a4, includeSections: Bool = false, includeSynopses: Bool = false,
        includeNotes: Bool = false, lockedPageStarts: [Int] = []
    ) {
        self.format = format
        self.includeSections = includeSections
        self.includeSynopses = includeSynopses
        self.includeNotes = includeNotes
        self.lockedPageStarts = lockedPageStarts
    }
}

/// `wrapLine`. The boundary is a UTF-16 index (`String.search`) that the TS then uses as a code
/// point index (`Array.from(rest).slice`): replicated as is (see PARITY-QUIRKS).
func wrapLine(_ line: String, width: Int) -> [String] {
    // At least one byte per code point: a line of `width` bytes or fewer cannot be longer.
    if line.utf8.count <= width { return [line] }
    var rest = Array(line.unicodeScalars)
    if rest.count <= width { return [line] }

    var output: [String] = []
    while rest.count > width {
        let candidate = rest[0..<width]
        var candidateLength = 0
        var boundary = -1  // UTF-16 index of the last run of whitespace (`/\s+\S*$/`)
        var inRun = false
        for s in candidate {
            if isSpaceScalar(s) {
                if !inRun { boundary = candidateLength }
                inRun = true
            } else {
                inRun = false
            }
            candidateLength += s.value > 0xFFFF ? 2 : 1
        }
        let cut = boundary > Int(Double(width) * 0.45) ? boundary : candidateLength
        let head = min(cut, rest.count)
        output.append(trimmedEnd(rest[0..<head]))
        var start = head
        while start < rest.count, isSpaceScalar(rest[start]) { start += 1 }
        rest = Array(rest[start...])
    }
    var tail = String.UnicodeScalarView()
    tail.append(contentsOf: rest)
    output.append(String(tail))
    return output
}

public func wrapElement(_ element: Element) -> [String] {
    let width = pageWidth(element.kind)
    return splitOnLF(printedText(element)).flatMap { wrapLine($0, width: width) }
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
        let lines = wrapElement(element)
        let leading = [.dialogue, .parenthetical, .lyrics].contains(element.kind) ? 0 : 1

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
                leading + lines.count + (parenthetical.map { wrapElement($0).count } ?? 0)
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
