import FountainCore
import Foundation

/// The six elements of the line bar (Scene · Action · Character · Dialogue · Parenthetical ·
/// Transition), in the order of the segmented control and of the ⇥ cycle.
public enum BarElement: String, CaseIterable, Sendable {
    case scene, action, character, dialogue, parenthetical, transition
}

/// An edit of the text plus where the caret goes afterwards (absolute offset in the NEW text).
public struct LineBarEdit: Sendable, Equatable {
    public var edit: TextEdit
    public var caret: Int
}

/// Pure line bar model: which element the caret line is, and the text edits ⇥ / ⇧⇥ / ↩ / a click
/// on a segment stand for. The editor applies the edit through the text view (undoable).
///
/// The rules are Final Draft's (owner decision, 2026-11-29); the Electron build had none (its Tab
/// indents). Full table in `docs/ARCHITECTURE.md`.
///
///  ↩ at the END of a non-empty line, next element:
///    Scene → Action · Action → Action · Character → Dialogue · Parenthetical → Dialogue ·
///    Dialogue → Action · Transition → Scene
///    (a cue and its speech stay together: one line break; otherwise a blank line separates).
///  ⇥ re-types the line, or the empty line, to:
///    Scene → Action · Action → Character · Character → Transition · Dialogue → Parenthetical ·
///    Parenthetical → Dialogue · Transition → Scene;  ⇧⇥ walks the same table backwards.
///  An EMPTY line has the element its position implies (`emptyLineContext`): under a Character, an anticipated
///  Character (`anticipatesCharacter`) or a Parenthetical it is Dialogue, after a blank line that follows a Transition it is Scene,
///  otherwise Action. ⇥ on it starts the next element: `@` (Character), `()` (Parenthetical),
///  `INT. ` (Scene), `>` (Transition); nothing for Action (it already is one).
public enum LineBarModel {
    public static func element(of kind: LineKind) -> BarElement? {
        switch kind {
        case .sceneHeading: return .scene
        case .action, .lyrics, .centered: return .action
        case .character: return .character
        case .dialogue: return .dialogue
        case .parenthetical: return .parenthetical
        case .transition: return .transition
        default: return nil
        }
    }

    /// ⇥ target of an element (Final Draft).
    public static func tabNext(_ e: BarElement?) -> BarElement {
        switch e {
        case .scene: return .action
        case .action, .none: return .character
        case .character: return .transition
        case .dialogue: return .parenthetical
        case .parenthetical: return .dialogue
        case .transition: return .scene
        }
    }

    /// ⇧⇥ target: the table read backwards.
    public static func tabPrevious(_ e: BarElement?) -> BarElement {
        switch e {
        case .scene: return .transition
        case .action, .none: return .scene
        case .character: return .action
        case .dialogue: return .parenthetical
        case .parenthetical: return .dialogue
        case .transition: return .character
        }
    }

    /// ↩ target of an element (Final Draft).
    public static func returnNext(_ e: BarElement) -> BarElement {
        switch e {
        case .scene, .action, .dialogue: return .action
        case .character, .parenthetical: return .dialogue
        case .transition: return .scene
        }
    }

    /// Separator ↩ inserts after an element: its speech stays glued to a cue / parenthetical.
    public static func returnSeparator(_ e: BarElement) -> String {
        (e == .character || e == .parenthetical) ? "\n" : "\n\n"
    }

    /// Index of the line containing `offset` (the last line starting at or before it).
    public static func lineIndex(in lines: [LexedLine], containing offset: Int) -> Int {
        var lo = 0
        var hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lines[mid].from <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(lo - 1, 0)
    }

    private static func isBlank(_ line: LexedLine) -> Bool {
        line.kind == .empty || line.raw.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// True when the line at `index` is an Action only because nothing follows it yet: if a non-empty
    /// line came next, the Core lexer would read it as a Character cue (upper case, extensions such as
    /// `(V.O.)` or `^`, after a blank line; not a heading, transition, centered text or forced `!`).
    /// Decided by running the lexer on the document with a probe line after it, never by a copy of its rule.
    public static func anticipatesCharacter(_ doc: LexDocument, line index: Int) -> Bool {
        guard index >= 0, index < doc.lines.count else { return false }
        let line = doc.lines[index]
        guard line.kind == .action, !isBlank(line) else { return false }
        // Only while the next line is empty or missing: otherwise the lexer has decided.
        if index + 1 < doc.lines.count, !isBlank(doc.lines[index + 1]) { return false }
        let probed = doc.applying(TextEdit(range: line.to..<line.to, replacement: "\nx")).document
        return index < probed.lines.count && probed.lines[index].kind == .character
    }

    /// The element an empty line is in, from the line above it.
    public static func emptyLineContext(_ doc: LexDocument, at index: Int) -> BarElement {
        let lines = doc.lines
        guard index > 0 else { return .action }
        let above = lines[index - 1]
        if isBlank(above) {
            if index >= 2, lines[index - 2].kind == .transition { return .scene }
            return .action
        }
        if above.kind == .character || above.kind == .parenthetical { return .dialogue }
        // A cue with nothing under it yet is lexed as action: the cue it will be.
        if anticipatesCharacter(doc, line: index - 1) { return .dialogue }
        return .action
    }

    /// The element of the caret line (an empty line has its context element).
    public static func currentElement(_ doc: LexDocument, caret: Int) -> BarElement? {
        guard !doc.lines.isEmpty else { return nil }
        let i = lineIndex(in: doc.lines, containing: caret)
        let line = doc.lines[i]
        if isBlank(line) { return emptyLineContext(doc, at: i) }
        if anticipatesCharacter(doc, line: i) { return .character }
        return element(of: line.kind)
    }

    // MARK: Edits

    /// ⇥ (or ⇧⇥ with `backwards`). nil: nothing to change (the key is still consumed).
    public static func tabEdit(_ doc: LexDocument, caret: Int, backwards: Bool = false) -> LineBarEdit? {
        guard !doc.lines.isEmpty else { return nil }
        let i = lineIndex(in: doc.lines, containing: caret)
        let line = doc.lines[i]
        if isBlank(line) {
            let target = backwards ? tabPrevious(emptyLineContext(doc, at: i)) : tabNext(emptyLineContext(doc, at: i))
            let current = emptyLineContext(doc, at: i)
            guard target != current else { return nil }
            let text: String
            var back = 0
            switch target {
            case .character: text = "@"
            case .parenthetical: text = "()"; back = 1
            case .scene: text = "INT. "
            case .transition: text = ">"
            case .action, .dialogue: return nil
            }
            return LineBarEdit(
                edit: TextEdit(range: line.from..<line.to, replacement: text), caret: line.from + text.utf16.count - back)
        }
        guard let current = element(of: line.kind) else { return nil }
        let target = backwards ? tabPrevious(current) : tabNext(current)
        return retype(doc, line: line, to: target, verify: true)
    }

    /// Click on a segment.
    public static func setElementEdit(_ doc: LexDocument, caret: Int, element target: BarElement) -> LineBarEdit? {
        guard !doc.lines.isEmpty else { return nil }
        let line = doc.lines[lineIndex(in: doc.lines, containing: caret)]
        return retype(doc, line: line, to: target, verify: true)
    }

    /// ↩: only at the end of a non-empty line; elsewhere the plain line break applies.
    public static func returnEdit(_ doc: LexDocument, caret: Int) -> LineBarEdit? {
        guard !doc.lines.isEmpty else { return nil }
        let line = doc.lines[lineIndex(in: doc.lines, containing: caret)]
        guard caret == line.to, !isBlank(line), var current = element(of: line.kind) else { return nil }
        // A cue typed just now is still lexed as Action (nothing follows it): ↩ treats it as the cue it will be.
        if anticipatesCharacter(doc, line: lineIndex(in: doc.lines, containing: caret)) { current = .character }
        let separator = returnSeparator(current)
        return LineBarEdit(
            edit: TextEdit(range: caret..<caret, replacement: separator), caret: caret + separator.utf16.count)
    }

    // MARK: Re-typing a line

    private static func sourceText(_ doc: LexDocument, _ line: LexedLine) -> String {
        decodeUnits(doc.units[line.from..<line.to])
    }

    private static func decodeUnits(_ u: ArraySlice<UInt16>) -> String {
        String(decoding: u, as: UTF16.self)
    }

    /// The line's text without the syntax that made it an element (forcing character, parentheses,
    /// trailing `:`-less decoration is kept: only what re-typing must not duplicate).
    static func bareText(_ source: String, kind: LineKind) -> String {
        var s = source.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .sceneHeading, .action, .character, .transition, .lyrics, .centered:
            if let f = s.first, ".!@>~".contains(f), !(f == "." && s.dropFirst().first == ".") {
                s.removeFirst()
            }
            if kind == .centered, s.hasSuffix("<") { s.removeLast() }
        case .parenthetical:
            if s.hasPrefix("(") { s.removeFirst() }
            if s.hasSuffix(")") { s.removeLast() }
        default: break
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Spellings of `source` (a line of kind `kind`) as `target`, most natural first; the last of
    /// the list for Scene / Action / Character / Transition is the forced form, which always works.
    /// Dialogue and Parenthetical depend on the lines above (a cue), so they have no forced form.
    static func candidates(_ source: String, from kind: LineKind, to target: BarElement) -> [String] {
        let bare = bareText(source, kind: kind)
        switch target {
        case .scene: return bare.isEmpty ? ["INT. "] : [bare, "." + bare]
        case .action: return bare.isEmpty ? [""] : [bare, "!" + bare]
        case .character: return bare.isEmpty ? ["@"] : [bare.uppercased(), "@" + bare]
        case .dialogue: return bare.isEmpty ? [] : [bare]
        case .parenthetical: return [bare.isEmpty ? "()" : "(" + bare + ")"]
        case .transition: return bare.isEmpty ? [">"] : [bare.uppercased(), ">" + bare]
        }
    }

    /// The edit that re-types `line` to `target`: the first spelling the lexer, run on the real
    /// document, reads back as `target`; else the forced one. nil when it changes nothing or the
    /// target cannot be reached (Dialogue / Parenthetical without a cue above).
    private static func retype(_ doc: LexDocument, line: LexedLine, to target: BarElement, verify: Bool) -> LineBarEdit? {
        let source = sourceText(doc, line)
        let list = candidates(source, from: line.kind, to: target)
        func edit(_ text: String) -> LineBarEdit {
            let back = (target == .parenthetical && text == "()") ? 1 : 0
            return LineBarEdit(
                edit: TextEdit(range: line.from..<line.to, replacement: text), caret: line.from + text.utf16.count - back)
        }
        for text in list where text != source {
            let (after, _) = doc.applying(TextEdit(range: line.from..<line.to, replacement: text))
            if line.line < after.lines.count, element(of: after.lines[line.line].kind) == target { return edit(text) }
        }
        // No spelling lexes as the target in this document.
        if target == .dialogue || target == .parenthetical { return nil }
        if let forced = list.last, forced != source { return edit(forced) }
        return nil
    }
}
