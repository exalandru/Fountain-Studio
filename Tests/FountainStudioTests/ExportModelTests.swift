import AppKit
import FountainCore
@testable import FountainEditor
import Foundation
import FountainPDF
import PDFKit
import Testing
@testable import FountainStudio

/// The state behind the Export sheet: the preview's bytes are the plan's pages, option changes re-render.
@MainActor
@Suite struct ExportModelTests {
    func text(_ name: String) throws -> String {
        let url = DocumentTests.fixturesURL.appendingPathComponent(name + ".fountain")
        return decodeFountainText(Array(try Data(contentsOf: url)))
    }

    @Test func theSheetShowsTheEditorsPagesAndReRendersOnOptionChanges() async throws {
        for name in ["complet", "pagination-edge", "generated-120pages"] {
            let source = try text(name)
            let editor = makePagePlan(
                document: LexDocument(text: source), hidden: [],
                options: PlanOptions(format: .letter, showNotes: false, showSections: false, showSynopses: false))
            let model = ExportModel(text: source, name: name, currentScene: nil)
            await model.waitUntilRendered()
            #expect(model.pageCount == editor.pageCount, "\(name) letter")
            #expect(PDFDocument(data: model.data)?.pageCount == editor.pageCount)
            model.options.format = .a4
            try await Task.sleep(for: .milliseconds(50))
            await model.waitUntilRendered()
            let a4 = makePagePlan(
                document: LexDocument(text: source), hidden: [],
                options: PlanOptions(format: .a4, showNotes: false, showSections: false, showSynopses: false))
            #expect(model.pageCount == a4.pageCount, "\(name) a4")
            #expect(PDFDocument(data: model.data)?.page(at: 0)?.bounds(for: .mediaBox).width ?? 0 > 595 - 1)
        }
    }

    @Test func rangeAndSelectionDriveThePages() async throws {
        let model = ExportModel(text: try text("complet"), name: "complet", currentScene: "2")
        await model.waitUntilRendered()
        let all = model.pageCount
        model.range = .scenes
        try await Task.sleep(for: .milliseconds(50))
        await model.waitUntilRendered()
        #expect(model.options.content == .sides && model.options.sceneSelection == ["2"])
        #expect(model.pageCount == 1)
        model.toggleScene("2")
        try await Task.sleep(for: .milliseconds(50))
        await model.waitUntilRendered()
        #expect(model.pageCount == 0)
        model.range = .pages
        model.pageFrom = 2
        model.pageTo = 2
        try await Task.sleep(for: .milliseconds(50))
        await model.waitUntilRendered()
        // The title page stays, plus the one page asked for.
        #expect(model.pageCount == 2 && all > 2)
        let out = try DocumentTests.scratch().appendingPathComponent("out.pdf")
        try model.data.write(to: out)
        #expect(PDFDocument(url: out)?.pageCount == 2)
    }
}
