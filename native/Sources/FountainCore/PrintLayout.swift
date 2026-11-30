import Foundation

// The geometry that the editor draws and the PDF prints, in one place (decision D18: printed = displayed).
// Lengths are in em: 1 em = 12 pt printed = 1/6 in, so a Courier cell is 0.6 em and a text line is 1 em high.

/// Horizontal alignment of a printed line inside its box.
public enum PrintAlignment: Sendable, Equatable { case left, center, right }

/// Column of an element kind inside the 36 em (60 character) text column, from the mockup (`.e-chr`, `.e-dia`,
/// `.e-par`, `.e-trn`) and the paginator's column counts (38 / 35 / 26 / 16 characters).
public struct PrintColumn: Sendable, Equatable {
    public var leftEm: Double
    public var widthEm: Double
    public var alignment: PrintAlignment

    public init(leftEm: Double, widthEm: Double, alignment: PrintAlignment) {
        self.leftEm = leftEm
        self.widthEm = widthEm
        self.alignment = alignment
    }

    public static func of(_ kind: ElementKind?) -> PrintColumn {
        switch kind {
        case .character: return .init(leftEm: 13.2, widthEm: 22.8, alignment: .left)
        case .dialogue, .lyrics: return .init(leftEm: 6, widthEm: 21, alignment: .left)
        case .parenthetical: return .init(leftEm: 9.6, widthEm: 15.6, alignment: .left)
        case .transition: return .init(leftEm: 26.4, widthEm: 9.6, alignment: .right)
        case .centered: return .init(leftEm: 0, widthEm: 36, alignment: .center)
        default: return .init(leftEm: 0, widthEm: 36, alignment: .left)
        }
    }

    /// The column a page item is printed in: `(MORE)` sits in the dialogue column, `NAME (CONT'D)` in the character's.
    public static func of(_ kind: PageItemKind) -> PrintColumn {
        switch kind {
        case .more: return of(.dialogue)
        case .continued: return of(.character)
        default: return of(ElementKind(rawValue: kind.rawValue))
        }
    }
}

/// A line of the title page, positioned in em from the top left of the sheet.
public struct PrintedLine: Sendable, Equatable {
    public var text: String
    public var xEm: Double
    public var yEm: Double
    public var widthEm: Double
    public var alignment: PrintAlignment
    public var bold: Bool
}

/// Page size in em (US Letter 51 x 66, A4 210 x 297 mm).
public func pageSizeEm(_ format: PageFormat) -> (width: Double, height: Double) {
    format == .letter ? (51, 66) : (49.606, 70.157)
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

    public init(_ fields: OrderedMap<[String]>) {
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

    /// The lines of the title page, wrapped in Courier cells (0.6 em), positioned in em. One layout for the editor's
    /// title sheet and the PDF's first page.
    public func lines(format: PageFormat, cellWidth: CellWidth? = nil) -> [PrintedLine] {
        let size = pageSizeEm(format)
        let columnX = 6.0
        let columnW = size.width - 12
        var out: [PrintedLine] = []
        var y = size.height * 0.38

        func wrapped(_ texts: [String], widthEm: Double) -> [String] {
            let cells = max(1, Int(floor(widthEm / 0.6 + 1e-6)))
            return texts.flatMap { splitOnLF($0) }.flatMap { wrapLine($0, width: cells, cells: cellWidth) }
        }
        func block(_ texts: [String], bold: Bool, upper: Bool = false) {
            guard !texts.isEmpty else { return }
            let source = upper ? texts.map { $0.uppercased() } : texts
            for line in wrapped(source, widthEm: columnW) {
                out.append(PrintedLine(text: line, xEm: columnX, yEm: y, widthEm: columnW, alignment: .center, bold: bold))
                y += 1
            }
            y += 1
        }
        // (An empty Title still takes its place, as in the PDF.)
        block(title.isEmpty ? [""] : title, bold: true, upper: true)
        block(credit, bold: false)
        block(authors, bold: false)
        block(source, bold: false)

        let footerY = size.height - 11
        if !footerLeft.isEmpty {
            var fy = footerY
            for line in wrapped(footerLeft, widthEm: columnW / 2) {
                out.append(PrintedLine(text: line, xEm: columnX, yEm: fy, widthEm: columnW / 2, alignment: .left, bold: false))
                fy += 1
            }
        }
        if !details.isEmpty {
            var fy = footerY
            let texts = details.flatMap { d -> [String] in
                var parts = d.value
                if parts.isEmpty { parts = [""] }
                parts[0] = "\(d.key): \(parts[0])"
                return parts
            }
            for line in wrapped(texts, widthEm: columnW / 2) {
                out.append(PrintedLine(text: line, xEm: size.width / 2, yEm: fy, widthEm: columnW / 2, alignment: .right, bold: false))
                fy += 1
            }
        }
        return out
    }
}

/// The screenplay with its `[[ ]]` notes added as `note` elements in document order, for a paginator told to include
/// notes (`withNotes` of `src/main/pdf/render.ts`). Everything else is untouched.
public func screenplayWithNotes(_ screenplay: Screenplay) -> Screenplay {
    var result = screenplay
    let notes: [Element] = screenplay.annotations.filter { $0.kind == .note }.map { a in
        Element(
            id: "note-\(a.range.from)", kind: .note, range: a.range, line: a.line,
            lineCount: splitOnLF(a.text).count, text: a.text,
            inline: [InlineSpan(text: a.text, bold: false, italic: false, underline: false, from: a.range.from, to: a.range.to)],
            forced: false)
    }
    result.elements = (screenplay.elements + notes).enumerated().sorted {
        $0.element.range.from != $1.element.range.from ? $0.element.range.from < $1.element.range.from : $0.offset < $1.offset
    }.map(\.element)
    return result
}

/// A character cue as it is printed (print fix A): the dual-dialogue marker `^` ending a cue (`STEEL ^`,
/// `JULIE (V.O.) ^`) is Fountain syntax, not text. The source keeps it (I2); the PDF drops it with the space before it.
public func printedCueText(_ line: String) -> String {
    var units = Array(line.utf16)
    while let last = units.last, isJSSpace(last) { units.removeLast() }
    guard units.last == 0x5E, units.count > 1 else { return line }
    units.removeLast()
    while let last = units.last, isJSSpace(last) { units.removeLast() }
    return String(decoding: units, as: UTF16.self)
}
