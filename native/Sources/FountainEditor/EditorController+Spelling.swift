import AppKit
import FountainCore

/// Which parts of a script the spell checker may flag. Prose (action, dialogue, parentheticals, lyrics, centered text,
/// synopses, notes, section titles, title values) is checked; sluglines, cues, transitions, page breaks, title keys and
/// the boneyard are not, and a word that is a character name or a location of this script is never a mistake.
extension FountainEditorController {
    static let unchecked: Set<LineKind> = [.sceneHeading, .character, .transition, .pageBreak, .titlePageKey, .boneyard]

    /// `NSTextViewDelegate`: 0 drops the red dots the checker found in `range`.
    public func textView(_ textView: NSTextView, shouldSetSpellingState value: Int, range charRange: NSRange) -> Int {
        guard value != 0 else { return value }
        return isSpellingException(charRange) ? 0 : value
    }

    func isSpellingException(_ range: NSRange) -> Bool {
        let lines = lex.lines
        guard !lines.isEmpty else { return false }
        if Self.unchecked.contains(lines[LineBarModel.lineIndex(in: lines, containing: range.location)].kind) { return true }
        let ns = textStorage.string as NSString
        guard range.upperBound <= ns.length else { return false }
        return spellingExceptions().contains(ns.substring(with: range).lowercased())
    }

    /// Lower-cased words of the cues and of the sluglines (locations are proper names more often than not).
    func spellingExceptions() -> Set<String> {
        if let words = spellingExceptionWords { return words }
        var words = Set<String>()
        for line in lex.lines {
            switch line.kind {
            case .character, .sceneHeading: Self.addWords(of: line.text, to: &words)
            default: break
            }
        }
        spellingExceptionWords = words
        return words
    }

    private static func addWords(of text: String, to words: inout Set<String>) {
        for w in text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "\u{2019}" && $0 != "'" }) where w.count > 1 { words.insert(String(w)) }
    }
}
