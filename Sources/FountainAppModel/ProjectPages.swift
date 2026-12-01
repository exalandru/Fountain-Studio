import FountainCore
import Foundation

// The models of the project's Brief and World pages (plan step 6): what a page shows, derived from the project's files,
// and the edits as pure functions of those files. The session applies an edit as ONE undo step of the project's undo
// manager. Every edit returns the file through the same sanitiser as a read (`encoded()` then `init(decoding:)`), so what
// is held in memory is what the next load would give, and an edit that changes nothing is `false` (no undo step).

// MARK: Brief

/// One block of the Brief's "Collections": a collection of the membership, with its format and note.
public struct BriefCollection: Equatable, Sendable, Identifiable {
    public var name: String
    public var format: String
    public var note: String
    /// 0xRRGGBB, the collection's colour among the project's (membership order).
    public var colour: UInt32
    public var id: String { name }
}

/// What the Brief page shows. World rules are NOT here: the page only knows how many there are and where they live
/// (plan I-P3: one home per fact), so no editor for them can be built from this model.
public struct BriefPage: Equatable, Sendable {
    public var logline: String
    public var collections: [BriefCollection]
    public var themes: [BriefTheme]
    public var toneKeywords: [String]
    public var references: [BriefReference]
    public var moodImages: [String]
    /// The link row "World rules · N · One home: edited in World".
    public var worldRuleCount: Int
    public var worldLink: BibleTab { .world }

    /// `collections`: one block per collection folder of the membership, in order of first appearance, with its note from
    /// the manifest (an empty one when the manifest has none yet).
    public init(manifest: ManifestFile, world: WorldFile, index: ProjectIndex?) {
        logline = manifest.brief.logline
        themes = manifest.brief.themes
        toneKeywords = manifest.brief.toneKeywords
        references = manifest.brief.references
        moodImages = manifest.brief.moodImages
        worldRuleCount = world.rules.count
        let order = CollectionPalette.order(of: (index?.scripts ?? []).map(\.collection))
        collections = order.enumerated().map { i, name in
            let note = manifest.collections[name]
            return BriefCollection(name: name, format: note?.format ?? "", note: note?.note ?? "", colour: CollectionPalette.rgb(at: i))
        }
    }
}

public enum BriefEdits {
    private static func apply(_ manifest: inout ManifestFile, _ change: (inout ManifestFile) -> Void) -> Bool {
        var next = manifest
        change(&next)
        if let again = try? ManifestFile(decoding: next.encoded()) { next = again }
        guard next != manifest else { return false }
        manifest = next
        return true
    }

    public static func setLogline(_ m: inout ManifestFile, _ text: String) -> Bool { apply(&m) { $0.brief.logline = text } }

    /// The note and/or the format of a collection (nil = unchanged). A collection with neither is kept as an empty note.
    public static func setCollection(_ m: inout ManifestFile, folder: String, note: String? = nil, format: String? = nil) -> Bool {
        guard isCollectionFolderName(folder) else { return false }
        return apply(&m) {
            var entry = $0.collections[folder] ?? CollectionNote()
            if let note { entry.note = note }
            if let format { entry.format = format }
            $0.collections[folder] = entry
        }
    }

    public static func addTheme(_ m: inout ManifestFile, title: String, text: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines), x = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(t.isEmpty && x.isEmpty), m.brief.themes.count < 50 else { return false }
        return apply(&m) { $0.brief.themes.append(BriefTheme(title: t, text: x)) }
    }

    public static func setTheme(_ m: inout ManifestFile, at index: Int, title: String, text: String) -> Bool {
        guard m.brief.themes.indices.contains(index) else { return false }
        return apply(&m) { $0.brief.themes[index] = BriefTheme(title: title.trimmingCharacters(in: .whitespacesAndNewlines), text: text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    public static func removeTheme(_ m: inout ManifestFile, at index: Int) -> Bool {
        guard m.brief.themes.indices.contains(index) else { return false }
        return apply(&m) { $0.brief.themes.remove(at: index) }
    }

    /// Moves the theme at `from` so that it ends at `to` of the resulting list.
    public static func moveTheme(_ m: inout ManifestFile, from: Int, to: Int) -> Bool {
        guard m.brief.themes.indices.contains(from), m.brief.themes.indices.contains(to), from != to else { return false }
        return apply(&m) { let item = $0.brief.themes.remove(at: from); $0.brief.themes.insert(item, at: to) }
    }

    public static func addTone(_ m: inout ManifestFile, _ keyword: String) -> Bool { apply(&m) { $0.brief.toneKeywords.append(keyword) } }

    public static func removeTone(_ m: inout ManifestFile, _ keyword: String) -> Bool {
        guard m.brief.toneKeywords.contains(keyword) else { return false }
        return apply(&m) { $0.brief.toneKeywords.removeAll { $0 == keyword } }
    }

    public static func addReference(_ m: inout ManifestFile, title: String, year: String, note: String) -> Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, m.brief.references.count < 50 else { return false }
        return apply(&m) { $0.brief.references.append(BriefReference(title: title.trimmingCharacters(in: .whitespacesAndNewlines), year: year, note: note)) }
    }

    public static func setReference(_ m: inout ManifestFile, at index: Int, title: String, year: String, note: String) -> Bool {
        guard m.brief.references.indices.contains(index), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return apply(&m) { $0.brief.references[index] = BriefReference(title: title.trimmingCharacters(in: .whitespacesAndNewlines), year: year, note: note) }
    }

    public static func removeReference(_ m: inout ManifestFile, at index: Int) -> Bool {
        guard m.brief.references.indices.contains(index) else { return false }
        return apply(&m) { $0.brief.references.remove(at: index) }
    }

    /// `name` is a `moodImageName`; the file itself is written by the session with the same edit.
    public static func addMood(_ m: inout ManifestFile, name: String) -> Bool {
        guard isMoodImageName(name), m.brief.moodImages.count < 40, !m.brief.moodImages.contains(name) else { return false }
        return apply(&m) { $0.brief.moodImages.append(name) }
    }

    public static func removeMood(_ m: inout ManifestFile, name: String) -> Bool {
        guard m.brief.moodImages.contains(name) else { return false }
        return apply(&m) { $0.brief.moodImages.removeAll { $0 == name } }
    }

    /// The switch of one part of "What the assistant sees".
    public static func setSwitch(_ m: inout ManifestFile, _ key: ContextPartKey, on: Bool) -> Bool {
        apply(&m) {
            switch key {
            case .brief: $0.context.brief = on
            case .world: $0.context.world = on
            case .sheets: $0.context.sheets = on
            case .canon: $0.context.canon = on
            case .ideas: $0.context.ideas = on
            }
        }
    }

    /// A fresh mood image id (a valid `isCompanionId`).
    public static func newMoodID() -> String { UUID().uuidString.lowercased() }
}

// MARK: World

/// A sheet tag of an event: resolved by id; an id that no sheet has any more is shown dimmed (and kept).
public struct WorldSheetTag: Equatable, Sendable, Identifiable {
    public var id: String
    /// The sheet's name, nil when the sheet is gone.
    public var name: String?
    public var kind: BibleEntryKind?
    public var isDangling: Bool { name == nil }
}

public enum WorldModel {
    public static func tags(of event: WorldEvent, in bible: BibleFile) -> [WorldSheetTag] {
        event.sheets.map { id in
            let entry = bible.entries.first { $0.id == id }
            return WorldSheetTag(id: id, name: entry?.name, kind: entry?.kind)
        }
    }

    /// The glossary: the bible's concept sheets, by name (no second store, plan I-P3). Read only.
    public static func glossary(_ bible: BibleFile) -> [BibleEntry] {
        bible.entries.filter { $0.kind == .concept }.sorted { foldedCompare($0.name, $1.name) }
    }

    /// The definition shown beside a term: its `definition` field.
    public static func definition(of entry: BibleEntry) -> String { (entry.fields["definition"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func foldedCompare(_ a: String, _ b: String) -> Bool {
        let x = foldDiacritics(a).lowercased(), y = foldDiacritics(b).lowercased()
        return x == y ? a < b : x < y
    }

    public static func newID(_ prefix: String) -> String { prefix + "-" + UUID().uuidString.lowercased() }
}

public enum WorldEdits {
    private static func apply(_ world: inout WorldFile, _ change: (inout WorldFile) -> Void) -> Bool {
        var next = world
        change(&next)
        if let again = try? WorldFile(decoding: next.encoded()) { next = again }
        guard next != world else { return false }
        world = next
        return true
    }

    @discardableResult
    public static func addRule(_ w: inout WorldFile, text: String, id: String = WorldModel.newID("rule")) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, w.rules.count < 200 else { return false }
        return apply(&w) { $0.rules.append(WorldRule(id: id, text: text)) }
    }

    /// An empty text is refused (a rule is removed with `deleteRule`).
    public static func setRule(_ w: inout WorldFile, id: String, text: String) -> Bool {
        guard let i = w.rules.firstIndex(where: { $0.id == id }), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return apply(&w) { $0.rules[i].text = text }
    }

    public static func deleteRule(_ w: inout WorldFile, id: String) -> Bool {
        guard w.rules.contains(where: { $0.id == id }) else { return false }
        return apply(&w) { $0.rules.removeAll { $0.id == id } }
    }

    /// Puts rule `id` where rule `target` is now (before it when moving up, after it when moving down).
    public static func moveRule(_ w: inout WorldFile, id: String, onto target: String) -> Bool {
        guard let from = w.rules.firstIndex(where: { $0.id == id }), let to = w.rules.firstIndex(where: { $0.id == target }), from != to else { return false }
        return apply(&w) { let rule = $0.rules.remove(at: from); $0.rules.insert(rule, at: to) }
    }

    @discardableResult
    public static func addEvent(_ w: inout WorldFile, label: String, title: String, text: String, id: String = WorldModel.newID("event")) -> Bool {
        guard !(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty), w.events.count < 500 else { return false }
        return apply(&w) { $0.events.append(WorldEvent(id: id, label: label, title: title, text: text)) }
    }

    public static func setEvent(_ w: inout WorldFile, id: String, label: String? = nil, title: String? = nil, text: String? = nil) -> Bool {
        guard let i = w.events.firstIndex(where: { $0.id == id }) else { return false }
        return apply(&w) {
            if let label { $0.events[i].label = label }
            if let title { $0.events[i].title = title }
            if let text { $0.events[i].text = text }
        }
    }

    public static func deleteEvent(_ w: inout WorldFile, id: String) -> Bool {
        guard w.events.contains(where: { $0.id == id }) else { return false }
        return apply(&w) { $0.events.removeAll { $0.id == id } }
    }

    public static func addEventSheet(_ w: inout WorldFile, id: String, sheet: String) -> Bool {
        guard let i = w.events.firstIndex(where: { $0.id == id }), !w.events[i].sheets.contains(sheet) else { return false }
        return apply(&w) { $0.events[i].sheets.append(sheet) }
    }

    public static func removeEventSheet(_ w: inout WorldFile, id: String, sheet: String) -> Bool {
        guard let i = w.events.firstIndex(where: { $0.id == id }), w.events[i].sheets.contains(sheet) else { return false }
        return apply(&w) { $0.events[i].sheets.removeAll { $0 == sheet } }
    }

    public static func removeEventSource(_ w: inout WorldFile, id: String, at index: Int) -> Bool {
        guard let i = w.events.firstIndex(where: { $0.id == id }), w.events[i].sources.indices.contains(index) else { return false }
        return apply(&w) { $0.events[i].sources.remove(at: index) }
    }
}

// MARK: Relations (character inspector)

public enum RelationEdits {
    /// Adds a relation of `id` to `target` (text may be empty and edited after). Refused for itself, a missing sheet, a
    /// target the sheet already has, or a full list.
    public static func add(_ bible: inout BibleFile, id: String, target: String, text: String = "") -> Bool {
        guard id != target, let i = bible.entries.firstIndex(where: { $0.id == id }),
            bible.entries.contains(where: { $0.id == target }), !bible.entries[i].relations.contains(where: { $0.target == target }),
            bible.entries[i].relations.count < maxBibleRelations
        else { return false }
        bible.entries[i].relations.append(BibleRelation(target: target, text: jsonSafe(text)))
        bible.entries[i].updatedAt = BibleEdits.now()
        return true
    }

    public static func setText(_ bible: inout BibleFile, id: String, target: String, text: String) -> Bool {
        guard let i = bible.entries.firstIndex(where: { $0.id == id }), let r = bible.entries[i].relations.firstIndex(where: { $0.target == target }) else { return false }
        let next = jsonSafe(text)
        guard bible.entries[i].relations[r].text != next else { return false }
        bible.entries[i].relations[r].text = next
        bible.entries[i].updatedAt = BibleEdits.now()
        return true
    }

    public static func remove(_ bible: inout BibleFile, id: String, target: String) -> Bool {
        guard let i = bible.entries.firstIndex(where: { $0.id == id }), bible.entries[i].relations.contains(where: { $0.target == target }) else { return false }
        bible.entries[i].relations.removeAll { $0.target == target }
        bible.entries[i].updatedAt = BibleEdits.now()
        return true
    }

    /// At most `maxBibleRelationLength` UTF-16 units, as a read would cut it.
    private static func jsonSafe(_ text: String) -> String {
        let units = Array(text.utf16.prefix(maxBibleRelationLength))
        return String(decoding: units, as: UTF16.self)
    }
}

// MARK: What the assistant sees

public enum ProjectContextNames {
    /// The words of `text`, folded: letters and digits only, one space between.
    private static func words(_ text: String) -> String {
        var out = " "
        var gap = true
        for scalar in foldDiacritics(text).lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) { out.unicodeScalars.append(scalar); gap = false } else if !gap { out += " "; gap = true }
        }
        return out.hasSuffix(" ") ? out : out + " "
    }

    /// The names (and aliases) of the sheets that `texts` name as WHOLE WORDS, case and accents folded: a name inside
    /// another word does not match. These are the request's "relevant names" (selection and scene).
    public static func mentioned(in texts: [String], bible: BibleFile) -> [String] {
        let hay = words(texts.joined(separator: "\n"))
        guard hay.count > 2 else { return [] }
        var out: [String] = []
        for entry in bible.entries {
            for name in [entry.name] + entry.aliases {
                let needle = words(name)
                if needle.count > 2, hay.contains(needle) { out.append(entry.name); break }
            }
        }
        return out
    }
}

extension SessionModel {
    /// The inputs of the assistant context for a request about `selection` in `scene` (the caret's scene). Nil for a loose
    /// script: it sends no project (3b). THE ONE place the inputs are made: the commands and the panel both call it.
    public func projectContextInput(selection: String, scene: String) -> ProjectContextInput? {
        guard isProjectMember else { return nil }
        return ProjectContextInput(
            manifest: manifest, world: world, bible: bible, canon: canon, ideas: ideas, scriptPath: projectScriptPath,
            relevantNames: ProjectContextNames.mentioned(in: [selection, scene], bible: bible))
    }

    /// The context of a request, nil for a loose script.
    public func projectContext(selection: String, scene: String) -> ProjectContext? {
        projectContextInput(selection: selection, scene: scene).map(ProjectContextBuilder.build)
    }

    /// What the "What the assistant sees" panel shows for the same state: the same inputs, the same builder.
    public func assistantSees(selection: String, scene: String) -> AssistantSeesModel? {
        projectContextInput(selection: selection, scene: scene).map { AssistantSeesModel(context: ProjectContextBuilder.build($0), input: $0) }
    }
}

/// One row of the "What the assistant sees" panel.
public struct SeesRow: Equatable, Sendable, Identifiable {
    public var key: ContextPartKey
    public var title: String
    public var detail: String
    public var tokens: Int
    public var enabled: Bool
    /// The part has content (an empty canon or idea list has no part; its switch still works).
    public var hasContent: Bool
    /// The exact text of the part ("" when it has none).
    public var text: String
    /// Share of the biggest part, 0...1, for the bar.
    public var share: Double
    public var id: String { key.rawValue }
}

/// The panel: the rows of the parts the builder made, and the exact text sent.
public struct AssistantSeesModel: Equatable, Sendable {
    public var rows: [SeesRow]
    public var tokens: Int
    /// The exact context a request carries.
    public var text: String

    public init(context: ProjectContext, input: ProjectContextInput) {
        let biggest = max(1, context.parts.map(\.tokenEstimate).max() ?? 1)
        rows = ContextPartKey.allCases.map { key in
            let part = context.parts.first { $0.key == key }
            return SeesRow(
                key: key, title: Loc.string("sees.part." + key.rawValue), detail: Self.detail(key, input, hasContent: part != nil),
                tokens: part?.tokenEstimate ?? 0, enabled: Self.isOn(key, input.manifest.context), hasContent: part != nil,
                text: part?.text ?? "", share: part.map { Double($0.tokenEstimate) / Double(biggest) } ?? 0)
        }
        tokens = context.tokenEstimate
        text = context.text
    }

    static func isOn(_ key: ContextPartKey, _ s: ContextSwitches) -> Bool {
        switch key {
        case .brief: s.brief
        case .world: s.world
        case .sheets: s.sheets
        case .canon: s.canon
        case .ideas: s.ideas
        }
    }

    static func detail(_ key: ContextPartKey, _ input: ProjectContextInput, hasContent: Bool) -> String {
        if !hasContent { return Loc.string("sees.empty") }
        switch key {
        case .brief: return Loc.string("sees.detail.brief")
        case .world: return Loc.format("sees.detail.world", Loc.count("sees.rules", input.world.rules.count), Loc.count("sees.events", input.world.events.count))
        case .sheets: return Loc.count("sees.detail.sheets", input.bible.entries.count)
        case .canon: return Loc.count("sees.detail.canon", input.canon.facts.count)
        case .ideas: return Loc.count("sees.detail.ideas", input.ideas.cards.count)
        }
    }

    /// "≈ 4,180 tokens".
    public static func tokenLabel(_ n: Int) -> String { Loc.format("sees.tokens", StatsSummary.grouped(n)) }
    /// "≈ 4.2k tokens" (the header button).
    public static func shortTokenLabel(_ n: Int) -> String {
        Loc.format("sees.tokens", n >= 1_000 ? String(format: "%.1fk", Double(n) / 1_000) : "\(n)")
    }
}
