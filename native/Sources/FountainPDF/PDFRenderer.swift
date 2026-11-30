import AppKit
import CoreGraphics
import CoreText
import FountainCore
import Foundation

/// One text run of a printed page: where it is and how it is set. Pure data: the renderer draws exactly these, and the
/// tests read them to know what the page must say.
public struct PDFRun: Sendable, Equatable {
    public var text: String
    /// Points from the left edge / the top edge of the sheet to the left edge / top of the line box (12 pt high).
    public var x: Double
    public var top: Double
    public var width: Double
    public var alignment: PrintAlignment
    /// Style per character of `text` (bold, italic, underline).
    public var styles: [PDFStyle]
    public var grey = false
}

public struct PDFStyle: Sendable, Equatable {
    public var bold = false
    public var italic = false
    public var underline = false
}

public struct PDFPageLayout: Sendable {
    public var width: Double
    public var height: Double
    public var runs: [PDFRun]
    /// Paper tint (`#rrggbb`) of a revision page, nil for white paper.
    public var tint: String?
    /// Rows in reading order: runs sharing a top, left to right.
    public var rows: [String] {
        let groups = Dictionary(grouping: runs, by: { ($0.top * 100).rounded() })
        return groups.keys.sorted().map { key in groups[key]!.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }
    }
}

private let pt = 12.0  // 1 em
private let cell = 7.2  // one Courier cell

/// The lines of every printed page: title page first (when the plan has one), then the pages of the plan.
public func layoutPDFPages(_ plan: PDFPlan, options: PDFOptions) -> [PDFPageLayout] {
    let size = pageSizeEm(plan.format)
    let width = size.width * pt, height = size.height * pt
    var pages: [PDFPageLayout] = []

    if let title = plan.title {
        let runs = title.lines(format: plan.format, cellWidth: plan.cellWidth).filter { !$0.text.isEmpty }.map { line in
            PDFRun(
                text: line.text, x: line.xEm * pt, top: line.yEm * pt, width: line.widthEm * pt, alignment: line.alignment,
                styles: Array(repeating: PDFStyle(bold: line.bold), count: line.text.count))
        }
        pages.append(PDFPageLayout(width: width, height: height, runs: runs, tint: options.revision?.paperTint))
    }

    let contentLeft = 9 * pt
    // Where each element's printed text stands (characters of its plain text): a split element continues on the next page.
    var cursors: [Int: Int] = [:]
    let printed = Set(plan.pageIndexes)
    for index in plan.pagination.pages.indices {
        let page = plan.pagination.pages[index]
        let wanted = printed.contains(index)
        var runs: [PDFRun] = []
        // The label, not the position: page 1 carries none (the editor's rule), the others `2.`.
        if wanted, index > 0 {
            runs.append(PDFRun(text: page.number + ".", x: width - 6 * pt - 36, top: 3 * pt, width: 36, alignment: .right, styles: [PDFStyle()]))
        }
        if wanted, let revision = options.revision, revision.showsHeader {
            runs.append(PDFRun(text: revision.header, x: 6 * pt, top: 3 * pt, width: width - 18 * pt, alignment: .left, styles: Array(repeating: PDFStyle(), count: revision.header.count)))
        }
        var y = 6 * pt
        for item in page.items {
            y += Double(item.leadingLines) * pt
            let column = PrintColumn.of(item.kind)
            let x = contentLeft + column.leftEm * pt
            let w = column.widthEm * pt
            if wanted, item.kind == .sceneHeading, let s = item.sceneIndex, s < plan.screenplay.scenes.count, options.sceneNumbers != .none {
                let number = plan.screenplay.scenes[s].number
                let styles = Array(repeating: PDFStyle(bold: true), count: number.count)
                if options.sceneNumbers == .left || options.sceneNumbers == .both {
                    runs.append(PDFRun(text: number, x: 6 * pt, top: y, width: 30, alignment: .left, styles: styles))
                }
                if options.sceneNumbers == .right || options.sceneNumbers == .both {
                    runs.append(PDFRun(text: number, x: width - 6 * pt - 30, top: y, width: 30, alignment: .right, styles: styles))
                }
            }
            let bold = item.kind == .character || item.kind == .continued || (item.kind == .sceneHeading && options.headingsBold)
            let italic = item.kind == .note
            var plain: [Character] = []
            var styles: [PDFStyle] = []
            if let e = item.elementIndex, e < plan.screenplay.elements.count {
                let element = plan.screenplay.elements[e]
                for span in element.inline {
                    for c in span.text {
                        plain.append(c)
                        styles.append(PDFStyle(bold: bold || span.bold, italic: italic || span.italic, underline: span.underline))
                    }
                }
            }
            for rawLine in item.lines {
                // Print fix A: the dual-dialogue `^` of a cue is syntax, not printed.
                let line = item.kind == .character ? printedCueText(rawLine) : rawLine
                let chars = Array(line)
                var own = Array(repeating: PDFStyle(bold: bold, italic: italic), count: chars.count)
                if let e = item.elementIndex, let at = find(chars, in: plain, from: cursors[e, default: 0]) {
                    for k in 0..<chars.count { own[k] = styles[at + k] }
                    cursors[e] = at + chars.count
                }
                if wanted {
                    runs.append(PDFRun(text: line, x: x, top: y, width: w, alignment: column.alignment, styles: own, grey: item.kind == .note))
                    // A revision mark beside every printed line of a revised element (Electron `MARK_X` = 64 pt).
                    if options.revision?.marks == true, let e = item.elementIndex, plan.revisedElements.contains(e) {
                        runs.append(PDFRun(text: "*", x: width - 64, top: y, width: 10, alignment: .left, styles: [PDFStyle()]))
                    }
                }
                y += pt
            }
        }
        if wanted { pages.append(PDFPageLayout(width: width, height: height, runs: runs, tint: options.revision?.paperTint)) }
    }
    return pages
}

/// Index of `needle` in `hay` at or after `from` (first match), nil when the printed text is not a substring (upper-cased
/// headings, transformed text): such a line keeps the item's base style.
private func find(_ needle: [Character], in hay: [Character], from: Int) -> Int? {
    guard !needle.isEmpty, hay.count >= needle.count, from <= hay.count - needle.count else { return nil }
    var i = from
    while i <= hay.count - needle.count {
        if hay[i] == needle[0], Array(hay[i..<(i + needle.count)]) == needle { return i }
        i += 1
    }
    return nil
}

// MARK: Fonts

public enum PrintFonts {
    /// Courier Prime when registered (the app registers its bundled faces), else Courier: the same fallback as the editor.
    public static func font(size: CGFloat, bold: Bool, italic: Bool) -> CTFont {
        let name: String
        switch (bold, italic) {
        case (false, false): name = "CourierPrime-Regular"
        case (true, false): name = "CourierPrime-Bold"
        case (false, true): name = "CourierPrime-Italic"
        case (true, true): name = "CourierPrime-BoldItalic"
        }
        if let f = NSFont(name: name, size: size) { return f as CTFont }
        let fallback = NSFont(name: "Courier", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if traits.isEmpty { return fallback as CTFont }
        return (NSFont(descriptor: fallback.fontDescriptor.withSymbolicTraits(traits), size: size) ?? fallback) as CTFont
    }
}

// MARK: Drawing

private let ink = CGColor(srgbRed: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255, alpha: 1)
private let grey = CGColor(srgbRed: 0x66 / 255, green: 0x66 / 255, blue: 0x66 / 255, alpha: 1)

private func attributed(_ run: PDFRun) -> NSAttributedString {
    let out = NSMutableAttributedString()
    var i = 0
    let chars = Array(run.text)
    while i < chars.count {
        let style = i < run.styles.count ? run.styles[i] : PDFStyle()
        var j = i + 1
        while j < chars.count, (j < run.styles.count ? run.styles[j] : PDFStyle()) == style { j += 1 }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: PrintFonts.font(size: CGFloat(pt), bold: style.bold, italic: style.italic) as NSFont,
            .foregroundColor: NSColor(cgColor: run.grey ? grey : ink) ?? NSColor.black,
        ]
        if style.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        out.append(NSAttributedString(string: String(chars[i..<j]), attributes: attrs))
        i = j
    }
    return out
}

private func draw(_ run: PDFRun, in context: CGContext, pageHeight: Double) {
    guard !run.text.isEmpty else { return }
    let line = CTLineCreateWithAttributedString(attributed(run))
    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    let w = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
    let x: Double
    switch run.alignment {
    case .left: x = run.x
    case .center: x = run.x + (run.width - w) / 2
    case .right: x = run.x + run.width - w
    }
    // The line box is 12 pt high; the baseline sits the font's ascent below its top.
    context.textPosition = CGPoint(x: x, y: pageHeight - run.top - Double(ascent))
    CTLineDraw(line, context)
}

private func cgColor(hex: String) -> CGColor? {
    guard hex.count == 7, hex.hasPrefix("#"), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
    return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

private func drawWatermark(_ text: String, in context: CGContext, width: Double, height: Double) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let font = PrintFonts.font(size: 48, bold: true, italic: false)
    let attrs: [NSAttributedString.Key: Any] = [.font: font as NSFont, .foregroundColor: NSColor(cgColor: ink) ?? NSColor.black]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: trimmed, attributes: attrs))
    let w = CTLineGetTypographicBounds(line, nil, nil, nil)
    context.saveGState()
    context.setAlpha(0.12)
    context.translateBy(x: width / 2, y: height / 2)
    context.rotate(by: 35 * .pi / 180)
    context.textPosition = CGPoint(x: -w / 2, y: -17)
    CTLineDraw(line, context)
    context.restoreGState()
}

/// The PDF of a plan. Fonts are embedded by CoreGraphics; the text stays text (searchable, extractable).
public func renderPDF(_ plan: PDFPlan, options: PDFOptions) -> Data {
    let layouts = layoutPDFPages(plan, options: options)
    let data = NSMutableData()
    guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return Data() }
    let size = pageSizeEm(plan.format)
    // The paper sizes of the Electron export: US Letter 612 x 792, A4 595.28 x 841.89 (not the em grid's rounding).
    let paper = plan.format == .letter ? CGSize(width: 612, height: 792) : CGSize(width: 595.28, height: 841.89)
    _ = size
    var box = CGRect(origin: .zero, size: paper)
    var info: [CFString: Any] = [kCGPDFContextCreator: "Fountain Studio"]
    if !options.documentTitle.isEmpty { info[kCGPDFContextTitle] = options.documentTitle }
    guard let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return Data() }
    for layout in layouts {
        context.beginPDFPage(nil)
        if let tint = layout.tint, let color = cgColor(hex: tint) {
            context.setFillColor(color)
            context.fill(CGRect(origin: .zero, size: paper))
        }
        drawWatermark(options.watermark, in: context, width: paper.width, height: paper.height)
        for run in layout.runs { draw(run, in: context, pageHeight: paper.height) }
        context.endPDFPage()
    }
    if layouts.isEmpty {  // a script of no pages still gives a valid, blank document
        context.beginPDFPage(nil)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

// MARK: Printing

import PDFKit

/// The print operation of an exported document: the very pages of the PDF, scaled to the paper. `file` sends the job to a
/// PDF file instead of a printer (tests, "Save as PDF"-style jobs); nil leaves the user's print panel to choose.
@MainActor
public func makePrintOperation(for document: PDFDocument, toFile file: URL? = nil) -> NSPrintOperation? {
    let info = NSPrintInfo()
    info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
    if let file {
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
    }
    guard let op = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return nil }
    if file != nil {
        op.showsPrintPanel = false
        op.showsProgressPanel = false
    }
    return op
}
