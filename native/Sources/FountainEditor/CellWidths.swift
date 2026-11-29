import AppKit
import CoreText
import FountainCore

/// Widths of graphemes in Courier cells, as CoreText sets them with the editor's font and its
/// fallbacks (decision D18: what the paginator counts is what the editor draws and the PDF prints).
/// Measured per grapheme and cached; safe to call from any thread.
public final class CellWidthProvider: @unchecked Sendable {
    public static let shared = CellWidthProvider()

    private let lock = NSLock()
    private var cache: [Character: Double] = [:]
    private let font: CTFont
    private let cell: Double

    public init(size: CGFloat = EditorMetrics.defaultEm) {
        let nsFont = EditorFonts.font(size: size, bold: false, italic: false)
        font = nsFont as CTFont
        var glyph = CGGlyph(0)
        var ch: UniChar = 0x4D  // "M"
        CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1)
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        cell = max(Double(advance.width), 0.001)
    }

    /// Cells taken by `character`.
    public func cells(_ character: Character) -> Double {
        if let v = character.asciiValue, v >= 0x20, v < 0x7F { return 1 }  // Courier Prime: one cell
        if character == "\t" { return 1 }  // the paragraph style's tab interval is one cell
        lock.lock()
        if let hit = cache[character] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let string = NSAttributedString(string: String(character), attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(string)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let value = (width / cell * 1000).rounded() / 1000
        lock.lock()
        cache[character] = value
        lock.unlock()
        return value
    }

    /// The function Core's pagination takes.
    public var function: CellWidth { { [self] in self.cells($0) } }
}
