import FountainCore
import Foundation

/// The three groups of the Bible's header (mockup: Characters · Locations · Notes).
public enum BibleTab: String, Sendable, CaseIterable {
    case characters, locations, notes
    public var titleKey: String { "bible.tab.\(rawValue)" }
    public var kinds: [BibleEntryKind] {
        switch self {
        case .characters: return [.character]
        case .locations: return [.location]
        case .notes: return [.object, .concept]
        }
    }
    public init(kind: BibleEntryKind) {
        switch kind {
        case .character: self = .characters
        case .location: self = .locations
        case .object, .concept: self = .notes
        }
    }
}

/// A card of the gallery: a sheet, or a name the script uses that has no sheet yet (a suggestion).
public struct BibleCard: Sendable, Equatable, Identifiable {
    public var id: String
    /// The sheet's id; nil for a suggestion.
    public var entryID: String?
    public var kind: BibleEntryKind
    public var name: String
    /// The first prose field that is not empty, in the order of the kind's fields.
    public var summary: String
    public var image: String?
    public var sceneCount: Int
    /// A sheet whose names the script no longer uses (characters and locations only).
    public var orphaned: Bool
    public var isSuggestion: Bool { entryID == nil }
}

/// A scene an entry appears in (click = go to the scene).
public struct BibleAppearance: Sendable, Equatable, Identifiable {
    public var id: Int { sceneIndex }
    public var sceneIndex: Int
    public var number: String
    public var title: String
    public var colour: SceneColourKind
    public var length: String
    public var offset: Int
    /// Dialogue lines the character speaks in the scene (0 for a location).
    public var lines: Int
}

/// Pure derivations of the Bible (I4: nothing here is stored; facts and appearances are recomputed from the
/// analysis on every change of the text, a sheet holds only what the author wrote).
public enum BibleModel {
    public static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }

    /// Every name a sheet covers, compared in upper case (as the Electron `coveredNames`).
    public static func covered(_ entry: BibleEntry) -> Set<String> {
        Set(([entry.name] + entry.aliases).map(key))
    }

    /// Names the script uses, by kind.
    static func scriptNames(_ analysis: ScriptAnalysis, _ kind: BibleEntryKind) -> [String] {
        switch kind {
        case .character: return analysis.characters.map(\.name)
        case .location: return analysis.locations.map(\.name)
        case .object, .concept: return []
        }
    }

    /// Scenes the entry appears in. A character appears in a scene where it speaks (or has a cue), a location
    /// in the scenes whose parsed location is one of its names; objects and notions have no counterpart in the
    /// parse, so nothing is derived for them.
    public static func appearances(of entry: BibleEntry, in analysis: ScriptAnalysis) -> [BibleAppearance] {
        let names = covered(entry)
        var out: [BibleAppearance] = []
        for scene in analysis.scenes {
            var lines = 0
            let match: Bool
            switch entry.kind {
            case .character:
                let mine = scene.characters.filter { names.contains(key($0.name)) }
                match = !mine.isEmpty
                lines = mine.reduce(0) { $0 + $1.lines }
            case .location:
                match = names.contains(key(scene.title))
            case .object, .concept:
                match = false
            }
            if match {
                out.append(BibleAppearance(
                    sceneIndex: scene.index, number: scene.number, title: scene.title, colour: scene.colour,
                    length: scene.length, offset: scene.offset, lines: lines))
            }
        }
        return out
    }

    /// Names of the script that no sheet of the same kind covers, in the order the script introduces them.
    public static func suggestions(_ bible: BibleFile, _ analysis: ScriptAnalysis, kind: BibleEntryKind) -> [String] {
        var claimed = Set<String>()
        for entry in bible.entries where entry.kind == kind { claimed.formUnion(covered(entry)) }
        var seen = Set<String>()
        return scriptNames(analysis, kind).filter { name in
            let k = key(name)
            return !k.isEmpty && !claimed.contains(k) && seen.insert(k).inserted
        }
    }

    /// Sheets of a character or a location none of whose names the script uses any more.
    public static func isOrphan(_ entry: BibleEntry, _ analysis: ScriptAnalysis) -> Bool {
        guard entry.kind == .character || entry.kind == .location else { return false }
        let used = Set(scriptNames(analysis, entry.kind).map(key))
        return covered(entry).isDisjoint(with: used)
    }

    static func summary(_ entry: BibleEntry) -> String {
        for field in entry.kind.fields {
            if let text = entry.fields[field]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return ""
    }

    static func matches(_ entry: BibleEntry, _ search: String) -> Bool {
        if search.isEmpty { return true }
        let hay = ([entry.name] + entry.aliases + entry.fields.entries.map(\.value)).joined(separator: " ")
        return foldedIncludes(hay, search)
    }

    /// The gallery of a tab: sheets first (kind, then name), then the suggestions. `search` keeps what matches
    /// a name, an alias or the prose (accents and case ignored).
    public static func cards(_ bible: BibleFile, _ analysis: ScriptAnalysis, tab: BibleTab, search: String = "") -> [BibleCard] {
        let f = search.trimmingCharacters(in: .whitespaces)
        let kinds = tab.kinds
        var out: [BibleCard] = []
        for entry in bible.canonicallyOrdered().entries where kinds.contains(entry.kind) && matches(entry, f) {
            out.append(BibleCard(
                id: entry.id, entryID: entry.id, kind: entry.kind, name: entry.name, summary: summary(entry),
                image: entry.image, sceneCount: appearances(of: entry, in: analysis).count,
                orphaned: isOrphan(entry, analysis)))
        }
        for kind in kinds {
            for name in suggestions(bible, analysis, kind: kind) where f.isEmpty || foldedIncludes(name, f) {
                let probe = BibleEntry(id: "suggestion", kind: kind, name: name)
                out.append(BibleCard(
                    id: "suggestion-\(kind.rawValue)-\(key(name))", entryID: nil, kind: kind, name: name, summary: "",
                    image: nil, sceneCount: appearances(of: probe, in: analysis).count, orphaned: false))
            }
        }
        return out
    }

    /// The header counts: sheets plus suggestions for characters and locations (the cast and the places of the
    /// script), sheets for notes.
    public static func counts(_ bible: BibleFile, _ analysis: ScriptAnalysis) -> [BibleTab: Int] {
        var out: [BibleTab: Int] = [:]
        for tab in BibleTab.allCases {
            let sheets = bible.entries.filter { tab.kinds.contains($0.kind) }.count
            let suggested = tab.kinds.reduce(0) { $0 + suggestions(bible, analysis, kind: $1).count }
            out[tab] = sheets + suggested
        }
        return out
    }
}

/// The edits of the Bible as pure functions of the file: the document applies them through
/// `updateCompanions`. `now` is epoch milliseconds, `id` a fresh sheet id.
public enum BibleEdits {
    public static func newID() -> String { "bib-" + UUID().uuidString.lowercased() }
    public static func now() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

    /// Adds a sheet. The script's spelling wins (a sheet "megalopole" beside MÉGALOPOLE would be orphaned at
    /// once); a name that already has a sheet of that kind returns that sheet instead (two sheets called ALICE
    /// would both look right in the gallery and only one would be written). Nil for an empty name or a full bible.
    @discardableResult
    public static func add(
        _ bible: inout BibleFile, kind: BibleEntryKind, name: String, analysis: ScriptAnalysis,
        id: String = newID(), at time: Double = now()
    ) -> String? {
        let typed = sanitizeBibleName(name)
        if typed.isEmpty { return nil }
        let wanted = scriptNames(analysis, kind).first { foldedEquals($0, typed) } ?? typed
        if let existing = bible.entries.first(where: { $0.kind == kind && covered($0).contains(key(wanted)) }) { return existing.id }
        guard bible.entries.count < maxBibleEntries else { return nil }
        bible.entries.append(BibleEntry(id: id, kind: kind, name: wanted, updatedAt: time))
        return id
    }

    static func scriptNames(_ analysis: ScriptAnalysis, _ kind: BibleEntryKind) -> [String] { BibleModel.scriptNames(analysis, kind) }
    static func key(_ s: String) -> String { BibleModel.key(s) }
    static func covered(_ e: BibleEntry) -> Set<String> { BibleModel.covered(e) }

    /// Renames a sheet; false when the name is empty or already an alias / name of the sheet unchanged.
    @discardableResult
    public static func rename(_ bible: inout BibleFile, id: String, to name: String, at time: Double = now()) -> Bool {
        let typed = sanitizeBibleName(name)
        guard !typed.isEmpty, let i = bible.entries.firstIndex(where: { $0.id == id }), bible.entries[i].name != typed else { return false }
        bible.entries[i].name = typed
        // The name is never also an alias.
        bible.entries[i].aliases.removeAll { foldedEquals($0, typed) }
        bible.entries[i].updatedAt = time
        return true
    }

    /// Adds an alias (at most 50, folded-unique, never the sheet's own name).
    @discardableResult
    public static func addAlias(_ bible: inout BibleFile, id: String, alias: String, at time: Double = now()) -> Bool {
        let typed = sanitizeBibleName(alias)
        guard !typed.isEmpty, let i = bible.entries.firstIndex(where: { $0.id == id }) else { return false }
        let entry = bible.entries[i]
        guard entry.aliases.count < maxBibleAliases, !foldedEquals(entry.name, typed),
            !entry.aliases.contains(where: { foldedEquals($0, typed) })
        else { return false }
        bible.entries[i].aliases.append(typed)
        bible.entries[i].updatedAt = time
        return true
    }

    @discardableResult
    public static func removeAlias(_ bible: inout BibleFile, id: String, alias: String, at time: Double = now()) -> Bool {
        guard let i = bible.entries.firstIndex(where: { $0.id == id }),
            bible.entries[i].aliases.contains(where: { foldedEquals($0, alias) })
        else { return false }
        bible.entries[i].aliases.removeAll { foldedEquals($0, alias) }
        bible.entries[i].updatedAt = time
        return true
    }

    /// Sets one prose field of the kind (an empty text removes it). False when nothing changes or the key is not
    /// a field of the sheet's kind.
    @discardableResult
    public static func setField(_ bible: inout BibleFile, id: String, field: String, text: String, at time: Double = now()) -> Bool {
        guard let i = bible.entries.firstIndex(where: { $0.id == id }), bible.entries[i].kind.fields.contains(field) else { return false }
        let clean = sanitizeBibleField(text)
        let old = bible.entries[i].fields[field] ?? ""
        guard old != clean else { return false }
        if clean.isEmpty { bible.entries[i].fields[field] = nil } else { bible.entries[i].fields[field] = clean }
        bible.entries[i].updatedAt = time
        return true
    }

    @discardableResult
    public static func setImage(_ bible: inout BibleFile, id: String, image: String?, at time: Double = now()) -> Bool {
        guard let i = bible.entries.firstIndex(where: { $0.id == id }), bible.entries[i].image != image else { return false }
        bible.entries[i].image = image
        bible.entries[i].updatedAt = time
        return true
    }

    @discardableResult
    public static func delete(_ bible: inout BibleFile, id: String) -> BibleEntry? {
        guard let i = bible.entries.firstIndex(where: { $0.id == id }) else { return nil }
        return bible.entries.remove(at: i)
    }
}
