import FountainCore
import Foundation

/// What the view needs from Core's pagination, in terms of source lines. Pure and `Sendable`:
/// computed off the main actor from a lexed + parsed document, applied on the main actor.
///
/// How a page break is rendered without touching the text (D5):
///  * the text container is a plain rectangle; a sheet break is paragraph spacing: the line before
///    the first line of the next sheet gets `paragraphSpacing` = the free rows of the sheet plus the
///    gap between the sheets (which holds the `(MORE)` row of this sheet and the `NAME (CONT'D)` row of
///    the next), so TextKit itself puts the line on the next sheet;
///  * a paragraph that the paginator splits across two sheets is a `PagedFragment`: its lines that
///    would fall in the gap are drawn on the next sheet, and the paragraph that holds the last line
///    of the sheet gets the same spacing after it, so what follows starts where the text ends;
///  * `(MORE)` / `NAME (CONT'D)` take a line in the paginator's count; the view draws the two marker
///    lines in those reserved rows (they are not characters of the document);
///  * the paginator measures lines in the same cells the typesetter does (`CellWidthProvider`).
public struct PagePlan: Sendable, Equatable {
    /// Pages the sheets are drawn for (title page included when there is one).
    public var pageCount: Int = 1
    /// Label drawn at the top right of each display page, nil when none (title page, page 1).
    public var pageLabels: [String?] = [nil]
    /// Source line index -> space in em that must precede that line (realised as `paragraphSpacing`
    /// of the line before it): the free rows of a sheet plus the gap to the next one at a break.
    public var lineSpacing: [Int: Double] = [:]
    /// Per display page: the page ends with a `(MORE)` line / starts with a `(CONT'D)` line.
    public var endsWithMore: [Bool] = [false]
    public var startsWithContinued: [Bool] = [false]
    /// `NAME (CONT'D)` text for pages starting with one.
    public var continuedText: [Int: String] = [:]
    /// Scene start lines (ascending) and their numbers as displayed.
    public var sceneLines: [Int] = []
    public var sceneNumbers: [String] = []
    public var linesPerPage: Int = 54
    /// Source lines of elements the paginator splits across two sheets (their paragraphs may
    /// straddle a gap: they are laid out again whenever the plan changes).
    public var splitLines: Set<Int> = []
    /// The title block as the Electron PDF lays it out (nil when the script has none). Display only.
    public var title: TitleBlock?
    /// Completion values of the parse (characters, locations, times of day), most frequent first.
    public var completions = CompletionIndex()

    public init() {}
}

/// Title page content, as `src/main/pdf/render.ts` places it: Title (bold, upper case), Credit, Author(s) and Source
/// centred below one another from 38 % of the sheet height; Contact and Copyright bottom left; every other key
/// bottom right as `key: value`. Inline emphasis marks are not drawn.
public struct TitleBlock: Sendable, Equatable {
    public var title: [String] = []
    public var credit: [String] = []
    public var authors: [String] = []
    public var source: [String] = []
    public var footerLeft: [String] = []
    public var details: [(key: String, value: [String])] = []

    public static func == (a: TitleBlock, b: TitleBlock) -> Bool {
        a.title == b.title && a.credit == b.credit && a.authors == b.authors && a.source == b.source
            && a.footerLeft == b.footerLeft && a.details.count == b.details.count
            && zip(a.details, b.details).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    }

    init(_ fields: OrderedMap<[String]>) {
        func values(_ key: String) -> [String] { (fields[key] ?? []).map(stripEmphasis) }
        title = values("title")
        credit = values("credit")
        authors = values("author").isEmpty ? values("authors") : values("author")
        source = values("source")
        footerLeft = values("contact") + values("copyright")
        let ignored: Set<String> = ["title", "credit", "author", "authors", "source", "contact", "copyright"]
        for (key, value) in fields.entries where !ignored.contains(key) && !value.isEmpty {
            details.append((key, value.map(stripEmphasis)))
        }
    }
}

/// Planner inputs that depend on what the editor displays.
public struct PlanOptions: Sendable, Equatable {
    public var format: PageFormat
    public var showNotes: Bool
    public var showSections: Bool
    public var showSynopses: Bool

    public init(format: PageFormat, showNotes: Bool, showSections: Bool, showSynopses: Bool) {
        self.format = format
        self.showNotes = showNotes
        self.showSections = showSections
        self.showSynopses = showSynopses
    }
}

public func makePagePlan(document: LexDocument, hidden: [Bool], options: PlanOptions) -> PagePlan {
    let screenplay = parseScreenplay(document)
    let cells = CellWidthProvider.shared.function
    let pagination = paginateScreenplay(
        screenplay,
        options: PaginationOptions(
            format: options.format, includeSections: options.showSections,
            includeSynopses: options.showSynopses, includeNotes: options.showNotes,
            cellWidth: cells))
    var plan = makePagePlan(screenplay: screenplay, pagination: pagination, hidden: hidden, cellWidth: cells)
    plan.completions = buildCompletionIndex(screenplay)
    return plan
}

func makePagePlan(
    screenplay: Screenplay, pagination: PaginationResult, hidden: [Bool], cellWidth: CellWidth? = nil,
    emPoints: Double = Double(EditorMetrics.defaultEm)
) -> PagePlan {
    var plan = PagePlan()
    let lpp = pagination.linesPerPage
    plan.linesPerPage = lpp
    let elements = screenplay.elements
    let pages = pagination.pages
    let hasTitle = !screenplay.titlePage.fields.isEmpty
    if hasTitle { plan.title = TitleBlock(screenplay.titlePage.fields) }
    let offset = hasTitle ? 1 : 0
    let total = pages.count + offset
    plan.pageCount = total
    plan.pageLabels = Array(repeating: nil, count: total)
    plan.endsWithMore = Array(repeating: false, count: total)
    plan.startsWithContinued = Array(repeating: false, count: total)
    for (k, page) in pages.enumerated() where k > 0 { plan.pageLabels[k + offset] = page.number + "." }

    for scene in screenplay.scenes {
        plan.sceneLines.append(scene.line)
        plan.sceneNumbers.append(scene.number)
    }

    // The space between the end of the text area of sheet `d` and the start of the next one, in em:
    // the unused rows of the sheet's text area are not in it (the paginator's free lines are), the
    // (MORE) row is, and so is the (CONT'D) row of the next sheet. A break at an element boundary or
    // in the middle of an element is made of real paragraph spacing of this size: TextKit positions
    // everything below from it (a position that only the drawing knew about, the lines below it
    // were drawn on top of each other).
    let metrics = EditorMetrics(format: pagination.format)
    func gapEm(_ d: Int) -> Double {
        let more = d < plan.endsWithMore.count && plan.endsWithMore[d]
        let contd = d + 1 < plan.startsWithContinued.count && plan.startsWithContinued[d + 1]
        return Double(metrics.stride / metrics.em) - Double(lpp) + (more ? 1 : 0) + (contd ? 1 : 0)
    }

    func displayed(_ from: Int, _ to: Int) -> Int {
        var n = 0
        var j = max(from, 0)
        while j < to {
            if j >= hidden.count || !hidden[j] { n += 1 }
            j += 1
        }
        return n
    }

    /// Lines the sheet shows beyond the paginator's count: for each pair of consecutive elements,
    /// the displayed lines between them (blank lines the author typed, a visible note, a page
    /// break marker) minus the one blank line the paginator assumes. Subtracted from the free
    /// lines so a break is not pushed further than the page really needs.
    func drift(_ page: ScreenplayPage, isFirstSheetOfText: Bool = false) -> Int {
        var total = 0
        var previous: Int?
        // Blank lines (or hidden-text remains) typed before the very first element are rows too.
        if isFirstSheetOfText, let first = page.items.first(where: { $0.elementIndex != nil })?.elementIndex {
            total += displayed(0, elements[first].line)
        }
        for item in page.items {
            guard let e = item.elementIndex else { continue }
            if let p = previous, p != e {
                let end = elements[p].line + max(elements[p].lineCount, 1)
                total += displayed(end, elements[e].line) - item.leadingLines
            }
            previous = e
        }
        return total
    }

    // Title page: its own sheet, the first page of text starts on the next one.
    if hasTitle, let first = pages.first?.items.first(where: { $0.elementIndex != nil }),
        let e = first.elementIndex
    {
        let line = elements[e].line
        let n = displayed(0, line)
        plan.lineSpacing[line] = max(0, Double(lpp - n) + gapEm(0))
    }

    if pages.count > 1 {
        for k in 0..<(pages.count - 1) {
            let current = pages[k]
            let next = pages[k + 1]
            let d = k + offset
            plan.endsWithMore[d] = current.items.last?.kind == .more
            guard let head = next.items.first else { continue }
            if head.kind == .continued {
                plan.startsWithContinued[d + 1] = true
                plan.continuedText[d + 1] = head.text
            }
            let real = head.kind == .continued ? next.items.dropFirst().first : head
            guard let fragment = real, let e = fragment.elementIndex else { continue }
            // The sheet's last text continues into the next page: TextKit's flow does it.
            if current.items.contains(where: { $0.elementIndex == e }) {
                let el = elements[e]
                for l in el.line..<(el.line + max(el.lineCount, 1)) { plan.splitLines.insert(l) }
                // The gap goes after the paragraph (source line) that holds the last line of this sheet;
                // if that line is the last of a paragraph the break is between two paragraphs.
                // (An element can run over several sheets: count what the sheets up to this one hold.)
                let onSheet = pages[0...k].reduce(0) { total, page in
                    total + page.items.filter { $0.elementIndex == e }.reduce(0) { $0 + $1.lines.count }
                }
                var cumulative = 0
                var paragraph = max(el.lineCount, 1) - 1
                for (index, count) in wrappedLineCounts(el, cellWidth: cellWidth).enumerated() {
                    cumulative += count
                    if onSheet <= cumulative { paragraph = index; break }
                }
                // The sheet shows `drift` rows more (fewer when negative) than the paginator counted before the
                // split paragraph: the gap starts that many rows later (earlier), or the text below the gap
                // lands that many rows off its sheet and the first rows of the next sheet are drawn over each other.
                let splitDrift = Double(drift(current, isFirstSheetOfText: k == 0 && !hasTitle))
                plan.lineSpacing[el.line + paragraph + 1, default: 0] += max(0, gapEm(d) - splitDrift)
                continue
            }
            let lastElement = current.items.last(where: { $0.elementIndex != nil })?.elementIndex
            let endLine = lastElement.map { elements[$0].line + max(elements[$0].lineCount, 1) } ?? 0
            let line = elements[e].line
            let between = displayed(endLine, line)
            let free = lpp - current.usedLines - drift(current, isFirstSheetOfText: k == 0 && !hasTitle)
            plan.lineSpacing[line] = max(0, Double(free - between) + gapEm(d))
        }
    }
    compensateCollapsedHeights(&plan, hidden: hidden, emPoints: emPoints)
    return plan
}

/// Height TextKit gives a collapsed (hidden) paragraph, in points (`LineStyler.paragraphStyle`).
let collapsedLineHeightPoints: Double = 0.01

/// A collapsed line is not zero-high: each one adds `collapsedLineHeightPoints` to everything below it. Over a
/// script with sections, synopses or notes hidden (hundreds of such lines) the text drifts more than the gap
/// tolerance away from the sheets it is planned for, and the last row of a sheet is then taken for a line
/// that crosses the gap and drawn on the next sheet, over the rows already there. Each spacing is reduced
/// by the height of the collapsed lines laid out since the previous spacing, so the sheets and the text agree
/// at every break (the drift is bounded by one sheet's worth of hidden lines, not by the document's).
func compensateCollapsedHeights(_ plan: inout PagePlan, hidden: [Bool], emPoints: Double) {
    guard hidden.contains(true) else { return }
    let perLine = collapsedLineHeightPoints / emPoints
    var previous = 0
    for key in plan.lineSpacing.keys.sorted() {
        // Spacing keyed `key` is the paragraph spacing of line `key - 1`: the lines laid out since the
        // previous spacing was applied are previous...<key.
        var count = 0
        if key > previous {
            for j in previous..<min(key, hidden.count) where hidden[j] { count += 1 }
        }
        if let v = plan.lineSpacing[key] { plan.lineSpacing[key] = max(0, v - Double(count) * perLine) }
        previous = key
    }
}
