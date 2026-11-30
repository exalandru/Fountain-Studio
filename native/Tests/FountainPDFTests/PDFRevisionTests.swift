import AppKit
import Foundation
import FountainCore
import FountainEditor
import FountainPDF
import PDFKit
import Testing

/// The `pdfrev` options, derived from `src/main/pdf/render.ts` (`paperTint`, header, `MARK_X`, `onlyRevisedPages`,
/// `lockedPageStarts`): there is no Electron PDF golden of a revision, so these are table tests of the rules, drawn from
/// the same page plan as every other export. Print fix A (the dual-dialogue `^`) is witnessed here too.
@MainActor
@Suite struct PDFRevisionTests {
    let cells = CellWidthProvider.shared.function

    static let baseline = (1...12).map { n in
        "INT. LIEU \(n) - JOUR\n\n" + (1...9).map { "Action \(n).\($0) qui occupe une ligne entière de la page pour de bon." }.joined(separator: "\n\n")
    }.joined(separator: "\n\n") + "\n"

    func plan(_ current: String, _ configure: (inout PDFRevision) -> Void = { _ in }, options setup: (inout PDFOptions) -> Void = { _ in }) -> (PDFPlan, PDFOptions) {
        PDFFixtures.registerFonts()
        var o = PDFOptions()
        o.format = .letter
        o.includeTitlePage = false
        var r = PDFRevision(baseline: Self.baseline, current: current, colour: .pink, header: "PINK REVISION - 29/11/26")
        configure(&r)
        o.revision = r
        setup(&o)
        return (makePDFPlan(parseScreenplay(current), options: o, cellWidth: cells), o)
    }

    var changed: String { Self.baseline.replacingOccurrences(of: "Action 5.3 qui", with: "Action 5.3 révisée qui") }

    @Test func marksStandOnlyBesideTheLinesOfRevisedElements() {
        let (p, o) = plan(changed)
        let pages = layoutPDFPages(p, options: o)
        let marks = pages.flatMap(\.runs).filter { $0.text == "*" }
        #expect(!marks.isEmpty)
        // The right margin of Electron's `MARK_X` = 64 pt from the right edge, on the row of the printed line.
        for m in marks { #expect(m.x == pages[0].width - 64) }
        let revised = pages.flatMap { page in page.runs.filter { $0.text.contains("révisée") } }
        #expect(revised.count == 1)
        let markTops = Set(marks.map(\.top)), lineTops = Set(revised.map(\.top))
        #expect(lineTops.isSubset(of: markTops), "a mark beside the revised line")
        #expect(marks.count == 2, "the revised paragraph wraps to two printed lines: one mark each (as Electron)")
    }

    @Test func noRevisionNoMarks() {
        PDFFixtures.registerFonts()
        var o = PDFOptions(); o.includeTitlePage = false
        let p = makePDFPlan(parseScreenplay(changed), options: o, cellWidth: cells)
        #expect(layoutPDFPages(p, options: o).flatMap(\.runs).allSatisfy { $0.text != "*" })
    }

    @Test(arguments: [
        (PDFRevision.ColourMode.header, true, false),
        (.page, false, true),
        (.both, true, true),
    ] as [(PDFRevision.ColourMode, Bool, Bool)])
    func colourModeDecidesHeaderAndTint(mode: PDFRevision.ColourMode, header: Bool, tint: Bool) {
        let (p, o) = plan(changed) { $0.colourMode = mode }
        let pages = layoutPDFPages(p, options: o)
        #expect(pages.allSatisfy { page in page.runs.contains { $0.text == "PINK REVISION - 29/11/26" } == header })
        #expect(pages.allSatisfy { ($0.tint != nil) == tint })
        if tint { #expect(pages[0].tint == RevisionColour.pink.paper) }
    }

    @Test func whiteIsTheAbsenceOfARevisionTint() {
        let (p, o) = plan(changed) { $0.colour = .white }
        #expect(layoutPDFPages(p, options: o).allSatisfy { $0.tint == nil })
    }

    @Test func theHeaderSitsAtTheTopLeftAndTheTintIsPaintedInThePDF() throws {
        let (p, o) = plan(changed)
        let layouts = layoutPDFPages(p, options: o)
        let head = try #require(layouts[0].runs.first { $0.text.hasPrefix("PINK") })
        #expect(head.x == 72 && head.top == 36)
        let pdf = try #require(PDFDocument(data: renderPDF(p, options: o)))
        #expect(pdf.pageCount == p.pageCount)
        // Pixel of the margin: the paper colour of the revision.
        let page = try #require(pdf.page(at: 1))
        let image = page.thumbnail(of: CGSize(width: 306, height: 396), for: .mediaBox)
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let c = try #require(rep.colorAt(x: 4, y: 390)?.usingColorSpace(.sRGB))
        let want = RevisionColour.pink.paper.dropFirst()
        let r = Int(want.prefix(2), radix: 16)!, g = Int(want.dropFirst(2).prefix(2), radix: 16)!, b = Int(want.suffix(2), radix: 16)!
        #expect(abs(Int(c.redComponent * 255) - r) <= 12 && abs(Int(c.greenComponent * 255) - g) <= 12 && abs(Int(c.blueComponent * 255) - b) <= 12, "margin pixel \(c) (the thumbnail is colour managed: a few levels of drift)")
        #expect(c.greenComponent < c.redComponent - 0.05, "pink, not white paper")
    }

    @Test func onlyRevisedPagesKeepsExactlyThePagesWithARevisedLine() {
        let (all, _) = plan(changed)
        let (only, o) = plan(changed) { $0.onlyRevisedPages = true }
        #expect(all.revisedPageCount >= 1 && all.revisedPageCount < all.pagination.pages.count)
        #expect(only.pageIndexes.count == all.revisedPageCount)
        #expect(only.pageIndexes.allSatisfy { i in only.pagination.pages[i].elementIndexes.contains(where: only.revisedElements.contains) })
        #expect(layoutPDFPages(only, options: o).count == only.pageCount)
    }

    @Test func lockedPagesPinTheDraftsPagesAndNameWhatOverflowsAsA() {
        // Added lines overflow page 1 of the locked draft: with locked pages the overflow is `1A`, the next page stays `2`.
        let extra = Self.baseline.replacingOccurrences(of: "INT. LIEU 1 - JOUR\n\n", with: "INT. LIEU 1 - JOUR\n\n" + (1...7).map { "Ajout \($0) pour pousser le texte sur la page suivante." }.joined(separator: "\n\n") + "\n\n")
        let (locked, _) = plan(extra) { $0.lockedPages = true }
        let (free, _) = plan(extra) { $0.lockedPages = false }
        let labels = locked.pagination.pages.map(\.number)
        #expect(labels.contains { $0.hasSuffix("A") }, "\(labels)")
        #expect(free.pagination.pages.map(\.number).allSatisfy { $0.allSatisfy(\.isNumber) })
        // The locked page starts are the baseline's own pagination (Core paginates the locked draft again).
        let starts = lockedPageStarts(baseline: Self.baseline, current: extra, options: PaginationOptions(format: .letter, cellWidth: cells), includeNotes: false)
        let draftPages = paginateScreenplay(parseScreenplay(Self.baseline), options: PaginationOptions(format: .letter, cellWidth: cells)).pages.count
        #expect(starts.count == draftPages && draftPages >= 3)
        #expect(starts == starts.sorted() && starts.first == 1, "\(starts)")
    }

    @Test func ordinaryExportsAreUnchangedByTheRevisionCode() throws {
        PDFFixtures.registerFonts()
        for name in ["complet", "dual-dialogue"] {
            var o = PDFOptions(); o.format = .letter
            let p = makePDFPlan(parseScreenplay(try PDFFixtures.text(name)), options: o, cellWidth: cells)
            let layouts = layoutPDFPages(p, options: o)
            #expect(layouts.allSatisfy { $0.tint == nil })
            #expect(layouts.flatMap(\.runs).allSatisfy { $0.text != "*" })
        }
    }

    // MARK: Print fix A: the dual-dialogue `^`

    @Test func theDualDialogueCaretIsNeverPrinted() throws {
        PDFFixtures.registerFonts()
        let text = try PDFFixtures.text("dual-dialogue")
        #expect(text.contains("STEEL ^"), "the fixture has the marker in its source")
        var o = PDFOptions(); o.format = .letter
        let p = makePDFPlan(parseScreenplay(text), options: o, cellWidth: cells)
        let rows = layoutPDFPages(p, options: o).flatMap(\.runs).map(\.text)
        #expect(rows.contains("STEEL"))
        #expect(rows.allSatisfy { !$0.contains("^") }, "\(rows.filter { $0.contains("^") })")
        // And the PDF text itself.
        let pdf = try #require(PDFDocument(data: renderPDF(p, options: o)))
        #expect(!(pdf.string ?? "").contains("^"))
        // The source is untouched (I2): the plan's element still carries the marker.
        #expect(p.screenplay.elements.contains { $0.text == "STEEL ^" })
    }

    @Test func aCueWithExtensionsAndTheCaretPrintsTheExtension() throws {
        PDFFixtures.registerFonts()
        let text = "INT. SALLE - JOUR\n\nJULIE (V.O.) ^\nBonjour.\n\nMARC ^\nSalut.\n"
        var o = PDFOptions(); o.format = .letter; o.includeTitlePage = false
        let p = makePDFPlan(parseScreenplay(text), options: o, cellWidth: cells)
        let rows = layoutPDFPages(p, options: o).flatMap(\.runs).map(\.text)
        #expect(rows.contains("JULIE (V.O.)") && rows.contains("MARC") && rows.allSatisfy { !$0.contains("^") })
    }
}
