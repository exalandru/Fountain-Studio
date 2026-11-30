import FountainCore
import Foundation

/// Options of a PDF export (the Electron `PdfExportOptions` minus the revision block, which arrives with `pdfrev`).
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
    var pagination = paginateScreenplay(
        screenplay,
        options: PaginationOptions(
            format: options.format, includeSections: options.includeSections, includeSynopses: options.includeSynopses,
            includeNotes: options.includeNotes, cellWidth: cellWidth))
    var indexes = Array(pagination.pages.indices)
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
    return PDFPlan(format: options.format, screenplay: screenplay, pagination: pagination, title: title, pageIndexes: indexes, cellWidth: cellWidth)
}
