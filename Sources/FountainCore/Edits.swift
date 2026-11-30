import Foundation

extension Array where Self.Element == TextEdit {
    /// Applies a batch of edits given in the coordinates of `text` (UTF-16, non-overlapping), the
    /// way a text view applies one transaction. Returns nil when an edit is out of bounds or two
    /// edits overlap. Ties on the start keep the given order (the TS sorts stably).
    public func applied(to text: String) -> String? {
        let source = Units(text.utf16)
        let ordered = stableSorted(self) { $0.range.lowerBound - $1.range.lowerBound }
        var result = Units()
        var cursor = 0
        for edit in ordered {
            let from = edit.range.lowerBound
            let to = edit.range.upperBound
            if from < cursor || to > source.count || from > to { return nil }
            result.append(contentsOf: source[cursor..<from])
            result.append(contentsOf: edit.replacement.utf16)
            cursor = to
        }
        result.append(contentsOf: source[cursor...])
        return decode(result)
    }
}
