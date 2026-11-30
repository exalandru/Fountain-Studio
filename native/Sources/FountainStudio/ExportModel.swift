import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import FountainPDF
import Observation
import PDFKit

/// State of the Export PDF sheet. The pages come from `makePDFPlan` (Core's paginator with the editor's cell widths, the
/// plan the editor draws from) and are drawn by `renderPDF`; the preview is a PDFView on exactly the data that
/// Export… writes and Print… prints.
@MainActor
@Observable
final class ExportModel {
    enum Range: Hashable { case all, pages, scenes }

    /// The locked draft of a production revision (the script is locked): what the Revision group of the sheet compares with.
    struct RevisionContext: Equatable {
        var baseline: String
        var colour: RevisionColour
        var lockedAt: Double
    }

    let documentName: String
    let revisionContext: RevisionContext?
    @ObservationIgnored private let text: String
    let scenes: [(number: String, heading: String)]
    let hasTitlePage: Bool
    @ObservationIgnored private let screenplay: Screenplay
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    var options = PDFOptions() { didSet { if options != oldValue { schedule() } } }
    var pagesOnly = false { didSet { if pagesOnly != oldValue { schedule() } } }
    var pageFrom = 1 { didSet { if pageFrom != oldValue { schedule() } } }
    var pageTo = 1 { didSet { if pageTo != oldValue { schedule() } } }
    var currentPage = 0
    /// Incremented to scroll the options column down to the Revision group (the capture hook).
    var scrollToRevision = 0
    /// The Revision group's choices (only offered, and only applied, when the script is locked).
    var revisionColour: RevisionColour { didSet { if revisionColour != oldValue { schedule() } } }
    var revisionColourMode = PDFRevision.ColourMode.both { didSet { if revisionColourMode != oldValue { schedule() } } }
    var revisionMarks = true { didSet { if revisionMarks != oldValue { schedule() } } }
    var revisionLockedPages = true { didSet { if revisionLockedPages != oldValue { schedule() } } }
    var revisionOnlyRevised = false { didSet { if revisionOnlyRevised != oldValue { schedule() } } }
    /// Pages of the script that hold a revised line (the footer's `3 revised pages`).
    private(set) var revisedPages = 0

    private(set) var document: PDFDocument?
    private(set) var data = Data()
    private(set) var pageCount = 0
    /// Pages of the script itself (before the range / selection), for the range fields.
    private(set) var scriptPages = 1
    private(set) var rendering = true

    init(text: String, name: String, currentScene: String?, format: PageFormat = .letter, revision: RevisionContext? = nil) {
        documentName = name
        self.text = text
        revisionContext = revision
        revisionColour = revision?.colour ?? .blue
        let sp = parseScreenplay(text)
        screenplay = sp
        scenes = sp.scenes.map { ($0.number, $0.heading) }
        hasTitlePage = !sp.titlePage.fields.isEmpty
        var o = PDFOptions()
        o.format = format
        o.documentTitle = name
        o.sceneSelection = currentScene.map { [$0] } ?? Set(sp.scenes.prefix(1).map(\.number))
        options = o
        schedule(immediately: true)
    }

    var range: Range {
        get { options.content == .sides ? .scenes : (pagesOnly ? .pages : .all) }
        set {
            switch newValue {
            case .all: if options.content == .sides { options.content = .script }; pagesOnly = false
            case .pages: if options.content == .sides { options.content = .script }; pagesOnly = true
            case .scenes: options.content = .sides
            }
        }
    }

    func toggleScene(_ number: String) {
        if options.sceneSelection.contains(number) { options.sceneSelection.remove(number) } else { options.sceneSelection.insert(number) }
    }

    func go(to page: Int) {
        currentPage = min(max(page, 0), max(pageCount - 1, 0))
    }

    private var effective: PDFOptions {
        var o = options
        if pagesOnly && o.content == .script {
            o.pageFrom = pageFrom
            o.pageTo = max(pageFrom, pageTo)
        }
        if let ctx = revisionContext {
            var r = PDFRevision(
                baseline: ctx.baseline, current: text, colour: revisionColour,
                header: FountainDocument.revisionHeader(colour: revisionColour, lockedAt: ctx.lockedAt))
            r.colourMode = revisionColourMode
            r.marks = revisionMarks
            r.lockedPages = revisionLockedPages
            r.onlyRevisedPages = revisionOnlyRevised
            o.revision = r
        }
        return o
    }

    func schedule(immediately: Bool = false) {
        generation += 1
        let mine = generation
        let o = effective
        let sp = screenplay
        rendering = true
        task?.cancel()
        task = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(120)) }
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .userInitiated) { () -> (Data, Int, Int, Int) in
                let plan = makePDFPlan(sp, options: o, cellWidth: CellWidthProvider.shared.function)
                return (renderPDF(plan, options: o), plan.pageCount, plan.pagination.pages.count, plan.revisedPageCount)
            }.value
            guard let self, self.generation == mine, !Task.isCancelled else { return }
            self.data = result.0
            self.pageCount = result.1
            self.scriptPages = max(1, result.2)
            self.revisedPages = result.3
            self.document = PDFDocument(data: result.0)
            self.pageFrom = min(max(1, self.pageFrom), self.scriptPages)
            self.pageTo = min(max(self.pageFrom, self.pageTo), self.scriptPages)
            self.currentPage = min(self.currentPage, max(result.1 - 1, 0))
            self.rendering = false
        }
    }

    /// Blocks until the render of the current options is applied (capture scripts and tests).
    func waitUntilRendered() async {
        while rendering { try? await Task.sleep(for: .milliseconds(20)) }
    }
}
