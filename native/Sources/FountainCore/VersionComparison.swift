import Foundation

// The Versions sheet's comparison of a saved version with the current text, and the one-edit restores (I4: a restore
// is a text edit, one undo step). Pure: texts in, rows / paragraphs / `TextEdit`s out.

public enum VersionSceneStatus: String, Sendable, Equatable { case same, modified, added, removed, moved }

/// One line of the scene list: the scenes of the current text in order, with the scenes only the version has
/// (`removed`) placed after the scene that preceded them in the version.
public struct VersionSceneRow: Sendable, Equatable {
    public var number: String
    public var heading: String
    public var status: VersionSceneStatus
    /// 0-based index in the version's / the current text's scene list; nil when the scene is not there.
    public var thenIndex: Int?
    public var nowIndex: Int?
}

public enum ParagraphStatus: String, Sendable, Equatable { case same, removed, added, changed }

/// A word (or a space run) of a changed paragraph; `marked` words are the ones that differ.
public struct WordRun: Sendable, Equatable {
    public var text: String
    public var marked: Bool
}

public struct DiffParagraph: Sendable, Equatable {
    public var kind: ElementKind
    public var text: String
    public var status: ParagraphStatus
    /// Only for `changed`: the paragraph's words, the differing ones marked.
    public var words: [WordRun]
}

public struct VersionComparison: Sendable {
    public let version: Screenplay
    public let current: Screenplay
    public let rows: [VersionSceneRow]
    /// Lines the current text has that the version lacks / the other way round (`+14 / −6 lines`).
    public let linesAdded: Int
    public let linesRemoved: Int

    public var modified: Int { rows.filter { $0.status == .modified }.count }
    public var added: Int { rows.filter { $0.status == .added }.count }
    public var moved: Int { rows.filter { $0.status == .moved }.count }
    public var removed: Int { rows.filter { $0.status == .removed }.count }
    public var isIdentical: Bool { linesAdded == 0 && linesRemoved == 0 }

    public init(versionText: String, currentText: String) {
        let version = parseScreenplay(versionText)
        let current = parseScreenplay(currentText)
        self.version = version
        self.current = current
        let diff = diffLines(versionText, currentText)
        self.linesAdded = diff.added
        self.linesRemoved = diff.removed

        let changes = diffScenes(before: version, after: current)
        var byNow: [Int: SceneChange] = [:]
        var removedThen: [Int: SceneChange] = [:]
        for change in changes {
            if let a = change.afterIndex { byNow[a] = change } else if let b = change.beforeIndex { removedThen[b] = change }
        }
        func status(_ k: SceneChangeKind) -> VersionSceneStatus {
            switch k {
            case .added: return .added
            case .removed: return .removed
            case .modified: return .modified
            case .moved: return .moved
            }
        }
        var out: [VersionSceneRow] = []
        var emittedRemoved = Set<Int>()
        func emitRemovedAfter(thenPosition: Int) {
            // Removed scenes that directly follow `thenPosition` in the version.
            var next = thenPosition + 1
            while next <= version.scenes.count, let change = removedThen[next], !emittedRemoved.contains(next) {
                emittedRemoved.insert(next)
                out.append(VersionSceneRow(number: change.number, heading: change.heading, status: .removed, thenIndex: next - 1, nowIndex: nil))
                next += 1
            }
        }
        emitRemovedAfter(thenPosition: 0)
        for scene in current.scenes {
            let change = byNow[scene.index]
            let thenIndex = version.scenes.first(where: { exactlyEqual($0.id, scene.id) }).map { $0.index - 1 }
            out.append(
                VersionSceneRow(
                    number: scene.number, heading: scene.heading, status: change.map { status($0.kind) } ?? .same,
                    thenIndex: thenIndex, nowIndex: scene.index - 1))
            if let thenIndex { emitRemovedAfter(thenPosition: thenIndex + 1) }
        }
        // Anything not placed (its predecessors were all removed too).
        for (position, change) in removedThen.sorted(by: { $0.key < $1.key }) where !emittedRemoved.contains(position) {
            out.append(VersionSceneRow(number: change.number, heading: change.heading, status: .removed, thenIndex: position - 1, nowIndex: nil))
        }
        self.rows = out
    }

    // MARK: Side by side

    private static func signature(_ e: Element) -> String {
        e.kind.rawValue + "\t" + e.text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "\u{1}")
    }

    /// The paragraphs of the row's scene in the version (Then) and in the current text (Now), aligned: an element
    /// only on one side is removed / added, a removed and an added element of the same kind side by side are one
    /// `changed` paragraph with its words marked.
    public func paragraphs(for row: VersionSceneRow) -> (then: [DiffParagraph], now: [DiffParagraph]) {
        let before = row.thenIndex.map { version.scenes[$0].elements } ?? []
        let after = row.nowIndex.map { current.scenes[$0].elements } ?? []
        if row.thenIndex == nil {
            return ([], after.map { DiffParagraph(kind: $0.kind, text: $0.text, status: .added, words: []) })
        }
        if row.nowIndex == nil {
            return (before.map { DiffParagraph(kind: $0.kind, text: $0.text, status: .removed, words: []) }, [])
        }
        let diff = diffLines(before.map(Self.signature).joined(separator: "\n"), after.map(Self.signature).joined(separator: "\n"))
        var then: [DiffParagraph] = []
        var now: [DiffParagraph] = []
        var removedRun: [Element] = []
        var addedRun: [Element] = []
        func flush() {
            // Pair removed and added elements in order when they have the same kind.
            var r = 0, a = 0
            while r < removedRun.count || a < addedRun.count {
                if r < removedRun.count, a < addedRun.count, removedRun[r].kind == addedRun[a].kind {
                    let (old, new) = Self.wordDiff(removedRun[r].text, addedRun[a].text)
                    then.append(DiffParagraph(kind: removedRun[r].kind, text: removedRun[r].text, status: .changed, words: old))
                    now.append(DiffParagraph(kind: addedRun[a].kind, text: addedRun[a].text, status: .changed, words: new))
                    r += 1
                    a += 1
                } else if r < removedRun.count, a >= addedRun.count || removedRun[r].kind != addedRun[a].kind {
                    then.append(DiffParagraph(kind: removedRun[r].kind, text: removedRun[r].text, status: .removed, words: []))
                    r += 1
                } else {
                    now.append(DiffParagraph(kind: addedRun[a].kind, text: addedRun[a].text, status: .added, words: []))
                    a += 1
                }
            }
            removedRun = []
            addedRun = []
        }
        for line in diff.lines {
            switch line.kind {
            case .equal:
                flush()
                if let b = line.beforeLine, let a = line.afterLine {
                    then.append(DiffParagraph(kind: before[b - 1].kind, text: before[b - 1].text, status: .same, words: []))
                    now.append(DiffParagraph(kind: after[a - 1].kind, text: after[a - 1].text, status: .same, words: []))
                }
            case .removed: if let b = line.beforeLine { removedRun.append(before[b - 1]) }
            case .added: if let a = line.afterLine { addedRun.append(after[a - 1]) }
            }
        }
        flush()
        return (then, now)
    }

    /// Word-level comparison: tokens (words and the space runs between them) compared with the line diff, each token
    /// on its own line.
    static func wordDiff(_ old: String, _ new: String) -> (old: [WordRun], new: [WordRun]) {
        func tokens(_ s: String) -> [String] {
            var out: [String] = []
            var current = ""
            var inSpace = false
            for ch in s {
                let space = ch == " " || ch == "\n" || ch == "\t"
                if !current.isEmpty, space != inSpace { out.append(current); current = "" }
                current.append(ch)
                inSpace = space
            }
            if !current.isEmpty { out.append(current) }
            return out
        }
        let a = tokens(old), b = tokens(new)
        // Tokens never contain a line break (they are cut at white space), so one per line is safe.
        let diff = diffLines(a.joined(separator: "\n"), b.joined(separator: "\n"))
        var oldRuns: [WordRun] = [], newRuns: [WordRun] = []
        for line in diff.lines {
            switch line.kind {
            case .equal:
                oldRuns.append(WordRun(text: a[(line.beforeLine ?? 1) - 1], marked: false))
                newRuns.append(WordRun(text: b[(line.afterLine ?? 1) - 1], marked: false))
            case .removed: oldRuns.append(WordRun(text: a[(line.beforeLine ?? 1) - 1], marked: true))
            case .added: newRuns.append(WordRun(text: b[(line.afterLine ?? 1) - 1], marked: true))
            }
        }
        return (oldRuns, newRuns)
    }

    // MARK: Restore

    /// The edit that makes the whole current text the version's, in the current text's coordinates.
    public func restoreVersionEdit() -> TextEdit {
        TextEdit(range: 0..<current.source.utf16.count, replacement: version.source)
    }

    /// The edit that brings back the row's scene as the version had it: a modified scene is replaced, a removed one is
    /// inserted where it stood. Nil for scenes that have nothing to restore (same, added, moved).
    public func restoreSceneEdit(for row: VersionSceneRow) -> TextEdit? {
        let text = Array(version.source.utf16)
        func slice(_ r: SourceRange) -> String { String(decoding: text[r.from..<r.to], as: UTF16.self) }
        switch row.status {
        case .modified:
            guard let t = row.thenIndex, let n = row.nowIndex else { return nil }
            return TextEdit(range: current.scenes[n].range.from..<current.scenes[n].range.to, replacement: slice(version.scenes[t].range))
        case .removed:
            guard let t = row.thenIndex else { return nil }
            let eol = current.source.contains("\r\n") ? "\r\n" : "\n"
            let body = slice(version.scenes[t].range)
            // In front of the first current scene that followed it in the version.
            for later in version.scenes[(t + 1)...] {
                if let at = current.scenes.first(where: { exactlyEqual($0.id, later.id) }) {
                    return TextEdit(range: at.range.from..<at.range.from, replacement: body + eol + eol)
                }
            }
            // No later scene survived: at the end, set off by one blank line.
            let units = Array(current.source.utf16)
            var trailing = 0
            var i = units.count
            while i > 0, units[i - 1] == 0x0A || units[i - 1] == 0x0D {
                if units[i - 1] == 0x0A { trailing += 1 }
                i -= 1
            }
            let prefix = String(repeating: eol, count: max(0, 2 - trailing))
            return TextEdit(range: units.count..<units.count, replacement: prefix + body + eol)
        case .same, .added, .moved:
            return nil
        }
    }
}
