import AppKit
import Foundation
import FountainCore
import FountainEditor
import FountainPDF
import PDFKit
import Testing

enum PDFFixtures {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let fonts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/FountainStudio/Resources/Fonts")
    nonisolated(unsafe) static var registered = false
    @MainActor static func registerFonts() {
        if !registered { EditorFonts.register(directory: fonts); registered = true }
    }
    static var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasSuffix(".fountain") }
            .map { String($0.dropLast(".fountain".count)) }.sorted()
    }
    static func text(_ name: String) throws -> String { decodeFountainText(Array(try Data(contentsOf: root.appendingPathComponent(name + ".fountain")))) }
    static func normalised(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
    static func firstDiff(_ a: String, _ b: String) -> String {
        let x = Array(a), y = Array(b)
        var i = 0
        while i < min(x.count, y.count), x[i] == y[i] { i += 1 }
        return "diff at \(i): got «\(String(x[max(0, i - 15)..<min(x.count, i + 25)]))» expected «\(String(y[max(0, i - 15)..<min(y.count, i + 25)]))»"
    }
    static func tokens(_ s: String) -> [String] { s.split(whereSeparator: { $0.isWhitespace }).map(String.init).sorted() }
    /// Rows of a PDFKit page string: lines, whitespace normalised, empty ones dropped.
    static func rows(_ s: String) -> [String] { s.components(separatedBy: .newlines).map(normalised).filter { !$0.isEmpty } }
    static func compact(_ s: String) -> String { String(s.filter { !$0.isWhitespace }) }
    static func bag(_ s: String) -> [Character] { s.filter { !$0.isWhitespace }.sorted() }
    static func isLabel(_ s: String) -> Bool { s.range(of: #"^\d+[A-Z]*\.$"#, options: .regularExpression) != nil }
}

@MainActor
@Suite struct PDFExportTests {
    let cells = CellWidthProvider.shared.function

    /// One page plan: the editor's `makePagePlan` and the PDF come from the same paginator call, so page count,
    /// page labels and the first line of every page must agree (a consistency check of the renderer).
    @Test(arguments: ["letter", "a4"]) func pagesAndFirstLinesEqualTheEditorPlan(format: String) throws {
        PDFFixtures.registerFonts()
        let pf: PageFormat = format == "a4" ? .a4 : .letter
        var report: [String] = []
        for name in PDFFixtures.names {
            let text = try PDFFixtures.text(name)
            let doc = LexDocument(text: text)
            let editor = makePagePlan(document: doc, hidden: [], options: PlanOptions(format: pf, showNotes: false, showSections: false, showSynopses: false))
            var options = PDFOptions()
            options.format = pf
            let plan = makePDFPlan(parseScreenplay(doc), options: options, cellWidth: cells)
            let data = renderPDF(plan, options: options)
            let pdf = try #require(PDFDocument(data: data))
            #expect(pdf.pageCount == plan.pageCount, "\(name): pdf pages")
            #expect(plan.pageCount == editor.pageCount, "\(name): editor pages")
            let offset = plan.title == nil ? 0 : 1
            let firsts = plan.firstLines
            var firstOK = 0
            for d in 0..<min(pdf.pageCount, editor.pageCount) {
                // The label of the page: the editor's, the PDF's (page 1 and the title page carry none).
                let extracted = PDFFixtures.rows(pdf.page(at: d)?.string ?? "")
                let expectedLabel = editor.pageLabels[d]
                // PDFKit's reading order puts the label row anywhere in the page's text: look for it as a row or as
                // the first / last token of a row.
                let joined = extracted.joined(separator: " ")
                let found = expectedLabel.map { l in joined.split(separator: " ").contains(Substring(l)) } ?? true
                #expect(found, "\(name) page \(d): label \(String(describing: expectedLabel)) not found in «\(joined.prefix(80))»")
                if expectedLabel == nil {
                    #expect(!extracted.contains(where: { PDFFixtures.isLabel($0) }), "\(name) page \(d): unexpected label")
                }
                guard d >= offset, let line = firsts[d] else { continue }
                // Where the editor puts the page break: a spacing before this source line, or a split element.
                let atBreak = d == offset || editor.lineSpacing[line] != nil || editor.splitLines.contains(line)
                #expect(atBreak, "\(name) page \(d): first line \(line) is not a break of the editor plan")
                if atBreak { firstOK += 1 }
                // The page's first line, as the plan has it, is on the page (the layout puts it at the top row).
                let first = plan.pagination.pages[plan.pageIndexes[d - offset]].items.first?.lines.first ?? ""
                let layout = layoutPDFPages(plan, options: options)[d]
                let topRow = layout.runs.filter { $0.top >= 6 * 12 && $0.x >= 9 * 12 }.min { $0.top < $1.top }
                #expect(topRow?.text == first, "\(name) page \(d): top row of the layout «\(topRow?.text ?? "")» vs plan «\(first)»")
                let pageText = PDFFixtures.compact(pdf.page(at: d)?.string ?? "")
                #expect(pageText.contains(PDFFixtures.compact(first)), "\(name) page \(d): first line missing from the extraction")
            }
            report.append("\(format) \(name): pages=\(pdf.pageCount) editor=\(editor.pageCount) firstLineBreaksOK=\(firstOK)/\(max(0, pdf.pageCount - offset))")
        }
        try report.joined(separator: "\n").write(toFile: PDFFixtures.report("witness1-\(format).txt"), atomically: true, encoding: .utf8)
    }

    /// Text extraction (PDFKit) of every page equals the lines the plan puts on it, row by row, whitespace normalised
    /// (a row of one line: scene numbers, which PDFKit may order differently, are compared as a bag of words).
    @Test(arguments: ["letter", "a4"]) func extractedTextEqualsThePlanLines(format: String) throws {
        PDFFixtures.registerFonts()
        let pf: PageFormat = format == "a4" ? .a4 : .letter
        var report: [String] = []
        for name in PDFFixtures.names {
            var options = PDFOptions()
            options.format = pf
            options.sceneNumbers = .both
            let plan = makePDFPlan(parseScreenplay(try PDFFixtures.text(name)), options: options, cellWidth: cells)
            let bytes = renderPDF(plan, options: options)
            try bytes.write(to: URL(fileURLWithPath: PDFFixtures.report("pdf/\(name)-\(format).pdf")))
            let pdf = try #require(PDFDocument(data: bytes))
            let layouts = layoutPDFPages(plan, options: options)
            #expect(layouts.count == pdf.pageCount)
            var plain = options
            plain.sceneNumbers = .none
            let plainPlan = makePDFPlan(parseScreenplay(try PDFFixtures.text(name)), options: plain, cellWidth: cells)
            let plainPages = try #require(PDFDocument(data: renderPDF(plainPlan, options: plain)))
            var equal = 0, ordered = 0
            var orderIssues: [String] = []
            for (d, layout) in layouts.enumerated() {
                let expected = layout.rows.joined(separator: " ")
                let got = pdf.page(at: d)?.string ?? ""
                // Every character of the layout (scene numbers, labels, title page included) is on the page, and nothing else.
                let same = PDFFixtures.bag(got) == PDFFixtures.bag(expected)
                if same { equal += 1 }
                #expect(same, "\(name) page \(d): \(PDFFixtures.firstDiff(String(PDFFixtures.bag(got)), String(PDFFixtures.bag(expected))))")
                // Without the numbers in the margins, the body reads in the plan's order.
                if d >= (plan.title == nil ? 0 : 1) {
                    let page = plan.pagination.pages[plan.pageIndexes[d - (plan.title == nil ? 0 : 1)]]
                    // Print fix A: a cue's dual-dialogue `^` is syntax and is not printed.
                    let lines = page.items.flatMap { $0.kind == .character ? $0.lines.map(printedCueText) : $0.lines }.map(PDFFixtures.compact).joined()
                    let label = d > (plan.title == nil ? 0 : 1) ? page.number + "." : ""
                    var body = PDFFixtures.compact(plainPages.page(at: d)?.string ?? "")
                    // PDFKit's reading order may put the label row anywhere between two body rows: take it out wherever it is.
                    if !label.isEmpty {
                        var at = body.startIndex
                        while let r = body.range(of: label, range: at..<body.endIndex) {
                            var candidate = body
                            candidate.removeSubrange(r)
                            if candidate == lines { body = candidate; break }
                            at = r.upperBound
                        }
                    }
                    ordered += (body == lines) ? 1 : 0
                    if body != lines { orderIssues.append("\(name) page \(d): \(PDFFixtures.firstDiff(body, lines))") }
                }
            }
            report.append("\(format) \(name): pages=\(layouts.count) charactersEqual=\(equal)/\(layouts.count) bodyInPlanOrder=\(ordered)/\(max(0, layouts.count - (plan.title == nil ? 0 : 1)))")
            #expect(orderIssues.isEmpty, "\(orderIssues.prefix(5))")
        }
        try report.joined(separator: "\n").write(toFile: PDFFixtures.report("witness2-\(format).txt"), atomically: true, encoding: .utf8)
    }

    @Test func titlePageOnlyAndSidesAndWatermark() throws {
        PDFFixtures.registerFonts()
        let sp = parseScreenplay(try PDFFixtures.text("complet"))
        var o = PDFOptions()
        o.content = .titlePageOnly
        let t = makePDFPlan(sp, options: o, cellWidth: cells)
        #expect(t.pageCount == 1)
        o.content = .sides
        let first = try #require(sp.scenes.first?.number)
        o.sceneSelection = [first]
        let s = makePDFPlan(sp, options: o, cellWidth: cells)
        #expect(s.title == nil)
        #expect(s.pageCount >= 1 && s.screenplay.scenes.count == 1)
        let sides = try #require(PDFDocument(data: renderPDF(s, options: o)))
        #expect((sides.string ?? "").contains(sp.scenes[0].heading.uppercased()) || (sides.string ?? "").localizedCaseInsensitiveContains(sp.scenes[0].heading))
        o.content = .script
        o.watermark = "DRAFT"
        let w = makePDFPlan(sp, options: o, cellWidth: cells)
        let wm = try #require(PDFDocument(data: renderPDF(w, options: o)))
        #expect((wm.page(at: 0)?.string ?? "").contains("DRAFT") || (wm.string ?? "").contains("DRAFT"))
    }

    @Test func notesAreOnlyPrintedOnRequest() throws {
        PDFFixtures.registerFonts()
        let text = "INT. ROOM - DAY\n\nHe waits. [[remember the keys]]\n\nMARA\nHello.\n"
        let sp = parseScreenplay(text)
        var o = PDFOptions()
        let off = makePDFPlan(sp, options: o, cellWidth: cells)
        let offText = PDFDocument(data: renderPDF(off, options: o))?.string ?? ""
        #expect(offText.contains("remember") == false)
        o.includeNotes = true
        let on = makePDFPlan(sp, options: o, cellWidth: cells)
        #expect((PDFDocument(data: renderPDF(on, options: o))?.string ?? "").contains("remember the keys"))
    }

    @Test func emphasisReachesThePage() throws {
        let sp = parseScreenplay("INT. ROOM - DAY\n\nA **bold** and _under_ and *it* word.\n")
        let o = PDFOptions()
        let plan = makePDFPlan(sp, options: o, cellWidth: cells)
        let runs = layoutPDFPages(plan, options: o)[0].runs
        let action = try #require(runs.first { $0.text.hasPrefix("A bold") })
        #expect(action.styles.contains { $0.bold } && action.styles.contains { $0.underline } && action.styles.contains { $0.italic })
        #expect(action.text == "A bold and under and it word.")
    }

    /// Print… hands the same pages to NSPrintOperation; here to a file, never a printer.
    @Test func printOperationWritesAPDFFile() throws {
        PDFFixtures.registerFonts()
        let o = PDFOptions()
        let plan = makePDFPlan(parseScreenplay(try PDFFixtures.text("complet")), options: o, cellWidth: cells)
        let pdf = try #require(PDFDocument(data: renderPDF(plan, options: o)))
        let url = URL(fileURLWithPath: PDFFixtures.report("print-job.pdf"))
        try? FileManager.default.removeItem(at: url)
        let op = try #require(makePrintOperation(for: pdf, toFile: url))
        #expect(op.run())
        let printed = PDFDocument(url: url)
        #expect(printed?.pageCount == pdf.pageCount)
    }
}

extension PDFFixtures {
    static func report(_ name: String) -> String {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/agents/step8a/tests")
        let file = dir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return file.path
    }
}
