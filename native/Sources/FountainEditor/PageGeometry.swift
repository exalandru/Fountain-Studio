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
        switch kind {
        case .character: return .init(leftEm: 13.2, widthEm: 22.8, alignment: .left)
        case .dialogue, .lyrics: return .init(leftEm: 6, widthEm: 21, alignment: .left)
        case .parenthetical: return .init(leftEm: 9.6, widthEm: 15.6, alignment: .left)
        case .transition: return .init(leftEm: 26.4, widthEm: 9.6, alignment: .right)
        case .centered: return .init(leftEm: 0, widthEm: 36, alignment: .center)
        default: return .init(leftEm: 0, widthEm: 36, alignment: .left)
        }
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

    public init() {}
}
