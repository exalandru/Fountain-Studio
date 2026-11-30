import FountainCore
import Foundation

/// What a production revision adds to an export (Electron `PdfRevisionOptions`, mockup state `pdfrev`). The locked draft
/// (`baseline`) and the text being exported (`current`) are given as text: the revised lines, the locked page starts and
/// the pages to swap are all derived from them by Core, nothing is stored.
public struct PDFRevision: Sendable, Equatable {
    /// How the colour shows: a named header, a tinted page, or both.
    public enum ColourMode: String, Sendable, CaseIterable { case header, page, both }

    public var baseline: String
    public var current: String
    public var colour: RevisionColour
    /// The composed header, e.g. `BLUE REVISION - 29/11/26` (only the UI knows the language and the date).
    public var header: String
    public var colourMode: ColourMode = .both
    /// An asterisk in the right margin beside every printed line of a revised element.
    public var marks = true
    /// Pin the pages of the locked draft: what overflows page 12 is 12A, not a renumbered 13.
    public var lockedPages = true
    /// Only the pages a reader has to swap into their copy.
    public var onlyRevisedPages = false

    public init(baseline: String, current: String, colour: RevisionColour, header: String) {
        self.baseline = baseline
        self.current = current
        self.colour = colour
        self.header = header
    }

    /// The paper tint, nil when the pages stay white.
    public var paperTint: String? { colourMode == .header || colour == .white ? nil : colour.paper }
    public var showsHeader: Bool { colourMode != .page && !header.isEmpty }
}

/// Options of a PDF export (the Electron `PdfExportOptions`).
public struct PDFOptions: Sendable, Equatable {
    public enum SceneNumbers: String, Sendable, CaseIterable { case none, left, right, both }
    public enum Content: String, Sendable, CaseIterable {
        /// The whole script (all pages, or `pageFrom`...`pageTo`).
        case script
        /// Only the scenes of `sceneSelection` (sides), without a title page.
        case sides
        case titlePageOnly
    }

    public var format: PageFormat = .letter
    public var content: Content = .script
    public var sceneNumbers: SceneNumbers = .left
    public var headingsBold = true
    public var includeNotes = false
    public var includeSynopses = false
    public var includeSections = false
    /// Title page before the script when the script has one (Script only; sides never carry it).
    public var includeTitlePage = true
    public var watermark = ""
    /// 1-based inclusive page range of the script, nil = all.
    public var pageFrom: Int?
    public var pageTo: Int?
    /// Scene numbers (as displayed) printed by `.sides`.
    public var sceneSelection: Set<String> = []
    /// PDF document title (metadata).
    public var documentTitle = ""
    /// A production revision (the script is locked), nil for an ordinary export.
    public var revision: PDFRevision?

    public init() {}
}

/// The pages of one export, from the SAME paginator call the editor's page plan comes from (`paginateScreenplay` with
/// the editor's cell widths): the renderer never wraps or breaks a line itself.
public struct PDFPlan: Sendable {
    public var format: PageFormat
    public var screenplay: Screenplay
    public var pagination: PaginationResult
    public var title: TitleBlock?
    /// Pages of `pagination` printed (indexes into `pagination.pages`), after the range / selection.
    public var pageIndexes: [Int]
    /// The cell measure the plan was paginated with (the title page wraps with it too).
    public var cellWidth: CellWidth?
    /// Indexes into `screenplay.elements` of the elements holding a revised line (empty without a revision).
    public var revisedElements: Set<Int> = []
    /// Pages of the full pagination (before the range) holding a revised element.
    public var revisedPageCount = 0

    public var pageCount: Int { (title == nil ? 0 : 1) + pageIndexes.count }

    /// The first source line (0-based) of each printed body page, nil for the title page and empty pages.
    public var firstLines: [Int?] {
        var out: [Int?] = title == nil ? [] : [nil]
        for index in pageIndexes {
            let page = pagination.pages[index]
            let element = page.items.first(where: { $0.elementIndex != nil })?.elementIndex
            out.append(element.map { screenplay.elements[$0].line })
        }
        return out
    }
}

/// Builds the plan. `cellWidth` is the editor's measure (`CellWidthProvider.shared.function`); with it the lines break
/// where the editor's do. Pure and `Sendable`.
public func makePDFPlan(_ source: Screenplay, options: PDFOptions, cellWidth: CellWidth?) -> PDFPlan {
    var screenplay = options.includeNotes ? screenplayWithNotes(source) : source
    let title: TitleBlock?
    switch options.content {
    case .titlePageOnly:
        title = TitleBlock(source.titlePage.fields)
    case .script:
        title = options.includeTitlePage && !source.titlePage.fields.isEmpty ? TitleBlock(source.titlePage.fields) : nil
    case .sides:
        title = nil
        let ranges = source.scenes.filter { options.sceneSelection.contains($0.number) }.map(\.range)
        screenplay.elements = screenplay.elements.filter { e in ranges.contains { e.range.from >= $0.from && e.range.to <= $0.to } }
        screenplay.scenes = source.scenes.filter { options.sceneSelection.contains($0.number) }
    }
    var paginationOptions = PaginationOptions(
        format: options.format, includeSections: options.includeSections, includeSynopses: options.includeSynopses,
        includeNotes: options.includeNotes, cellWidth: cellWidth)
    if let revision = options.revision, revision.lockedPages, options.content == .script {
        paginationOptions.lockedPageStarts = lockedPageStarts(
            baseline: revision.baseline, current: revision.current, options: paginationOptions, includeNotes: options.includeNotes)
    }
    var pagination = paginateScreenplay(screenplay, options: paginationOptions)
    var indexes = Array(pagination.pages.indices)
    var revised = Set<Int>()
    if let revision = options.revision {
        revised = revisedElements(screenplay.elements, lines: revisedLines(baseline: revision.baseline, current: revision.current))
    }
    switch options.content {
    case .titlePageOnly:
        indexes = []
    case .script:
        let count = pagination.pages.count
        let from = min(count, max(1, options.pageFrom ?? 1))
        let to = min(count, max(from, options.pageTo ?? count))
        indexes = Array((from - 1)..<to)
    case .sides:
        if screenplay.elements.isEmpty { indexes = [] }
    }
    if options.content == .titlePageOnly { pagination.pages = [] }
    let revisedPages = Set(pagination.pages.indices.filter { pagination.pages[$0].elementIndexes.contains(where: revised.contains) })
    if options.revision?.onlyRevisedPages == true { indexes = indexes.filter(revisedPages.contains) }
    var plan = PDFPlan(format: options.format, screenplay: screenplay, pagination: pagination, title: title, pageIndexes: indexes, cellWidth: cellWidth)
    plan.revisedElements = revised
    plan.revisedPageCount = revisedPages.count
    return plan
}
