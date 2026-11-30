import AppKit
import FountainCore

/// Page scale and geometry of the script view.
///
/// Scale: the printed page is 12 pt Courier, 6 lines per inch, so 1 em = 12 pt = 1/6 in. The view
/// shows the page at the mockup's `--page-fs` (14.5 px), i.e. 1 em = 14.5 view points, a factor of
/// 14.5 / 12 = 1.2083 over the printed size. Every length below is expressed in em, which is how
/// `fs-main.html` states the page (`width: 51em; padding: 6em 6em 6em 9em`).
public struct EditorMetrics: Sendable, Equatable {
    public var em: CGFloat
    public var format: PageFormat

    public static let defaultEm: CGFloat = 14.5

    public init(format: PageFormat = .letter, em: CGFloat = EditorMetrics.defaultEm) {
        self.format = format
        self.em = em
    }

    /// Lines per page of the paginator (54 Letter, 58 A4).
    public var linesPerPage: Int { format.linesPerPage }
    /// US Letter 8.5 x 11 in = 51 x 66 em; A4 210 x 297 mm = 49.61 x 70.16 em.
    public var pageWidthEm: CGFloat { format == .letter ? 51 : 49.606 }
    public var pageHeightEm: CGFloat { format == .letter ? 66 : 70.157 }
    /// Margins: 1.5 in left (9 em), 1 in top (6 em). The text column is 6 in (36 em, 60 characters,
    /// where the paginator wraps action-like elements too: Q-width60) wide on both formats, so A4 loses its right margin
    /// rather than wrapping lines differently from `paginateScreenplay`.
    public var leftMarginEm: CGFloat { 9 }
    public var topMarginEm: CGFloat { 6 }
    public var columnWidthEm: CGFloat { 36 }

    /// Gap between sheets and the desk padding above the first one (`--s4`), bottom room for the line bar.
    public var pageGap: CGFloat { 24 }
    public var deskTop: CGFloat { 24 }
    public var deskBottom: CGFloat { 120 }

    public var pageWidth: CGFloat { pageWidthEm * em }
    public var pageHeight: CGFloat { pageHeightEm * em }
    public var stride: CGFloat { pageHeight + pageGap }

    /// View-space y of the top edge of display page `d`.
    public func pageTop(_ d: Int) -> CGFloat { deskTop + CGFloat(d) * stride }
    /// View-space y of the first text line of page `d`.
    public func contentTop(_ d: Int) -> CGFloat { pageTop(d) + topMarginEm * em }
    public func contentBottom(_ d: Int) -> CGFloat { contentTop(d) + CGFloat(linesPerPage) * em }
    public func documentHeight(pages: Int) -> CGFloat {
        pageTop(max(pages, 1)) - pageGap + deskBottom
    }

    /// Container-space (page 0 content top is y = 0) y where page `d`'s text area starts.
    func containerContentTop(_ d: Int) -> CGFloat { CGFloat(d) * stride }
}

/// Column of an element kind inside the 36 em text column, from the mockup (`.e-chr`, `.e-dia`,
/// `.e-par`, `.e-trn`) and the paginator's column counts (38 / 35 / 26 / 16 characters).
struct ElementColumn: Equatable {
    var leftEm: CGFloat
    var widthEm: CGFloat
    var alignment: NSTextAlignment

    static func of(_ kind: LineKind) -> ElementColumn {
        let c = PrintColumn.of(ElementKind(rawValue: kind.rawValue))
        let alignment: NSTextAlignment = c.alignment == .center ? .center : (c.alignment == .right ? .right : .left)
        return .init(leftEm: CGFloat(c.leftEm), widthEm: CGFloat(c.widthEm), alignment: alignment)
    }
}

/// Display options of the editor.
public struct EditorOptions: Sendable, Equatable {
    public var paper: PaperKind = .night
    public var format: PageFormat = .letter
    /// Margin notes: a marker in the right margin and a card beside the page (D13). Notes are never laid out in the page.
    public var showNotes = true
    public var showBoneyard = false
    public var showSynopses = false
    public var showSections = false
    public var showSceneNumbers = true
    /// Formatted mode: bold scene headings, emphasis and forcing syntax markers hidden.
    public var formatted = true
    public var focus = false
    public var typewriter = false
    /// ⇥ and ↩ rewrite the line (the line bar rules).
    public var elementCycling = true
    /// Context-aware completion popup (Better Fountain parity, autocomplete.ts).
    public var autocomplete = true
    /// Zoom of the desk (pages, text and margin furniture together; the printed page and its pagination do not change).
    public var zoom = 1.0

    public init() {}
}

/// The zoom steps of the View menu, the Display popover and Settings: 75 … 200 %.
public enum ZoomSteps {
    public static let steps: [Double] = [0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0]
    public static var minimum: Double { steps.first! }
    public static var maximum: Double { steps.last! }

    /// The step nearest to `value` (a stored value that is not a step, or garbage, falls back to 100 %).
    public static func nearest(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return steps.min { abs($0 - value) < abs($1 - value) } ?? 1
    }

    public static func larger(than value: Double) -> Double {
        let v = nearest(value)
        return steps.first { $0 > v + 0.0001 } ?? v
    }

    public static func smaller(than value: Double) -> Double {
        let v = nearest(value)
        return steps.last { $0 < v - 0.0001 } ?? v
    }

    public static func label(_ value: Double) -> String { "\(Int((nearest(value) * 100).rounded())) %" }
}
