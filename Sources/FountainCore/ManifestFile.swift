import Foundation

// `manifest.json` of a `.fountainproject` folder (docs/FORMAT.md, "Project folder (format 1)"): the
// project's name, its Brief, one note per collection, the "What the assistant sees" switches and the
// project's assistant memory. Sanitising rules are those of the companion files.

/// A theme of the Brief.
public struct BriefTheme: Equatable, Sendable {
    /// At most 120 units.
    public var title: String
    /// At most 1 000 units, newlines kept.
    public var text: String

    public init(title: String = "", text: String = "") {
        self.title = title
        self.text = text
    }
}

/// A reference work of the Brief (a film, a book).
public struct BriefReference: Equatable, Sendable {
    /// At most 200 units.
    public var title: String
    /// Free text ("1982", "1980s"), at most 20 units.
    public var year: String
    /// At most 500 units, newlines kept.
    public var note: String

    public init(title: String = "", year: String = "", note: String = "") {
        self.title = title
        self.year = year
        self.note = note
    }
}

/// The file name of a mood image of the Brief: `mood-<id>.<ext>`, `id` an `isCompanionId`, `ext` one of
/// `bibleImageExtensions`.
public func moodImageName(id: String, ext: String) -> String { "mood-\(id).\(ext)" }

/// Whether `name` is a valid mood image file name (a plain name: no path, no `..`, no separator, no
/// leading dot can pass, as for portraits).
public func isMoodImageName(_ name: String) -> Bool {
    guard name.utf8.starts(with: "mood-".utf8) else { return false }
    return bibleImageExtensions.contains { ext in
        let suffix = ".\(ext)"
        let prefixLength = "mood-".utf8.count
        guard name.utf8.count > prefixLength + suffix.utf8.count, name.utf8.reversed().starts(with: suffix.utf8.reversed())
        else { return false }
        let id = String(decoding: Array(name.utf8)[prefixLength..<(name.utf8.count - suffix.utf8.count)], as: UTF8.self)
        return isCompanionId(id)
    }
}

/// The Brief: what the author says about the universe in a few lines.
public struct ProjectBrief: Equatable, Sendable {
    /// At most 1 000 units, newlines kept.
    public var logline: String
    /// At most 50.
    public var themes: [BriefTheme]
    /// At most 40 keywords of at most 40 units; empty ones and ones equal under `foldDiacritics` dropped.
    public var toneKeywords: [String]
    /// At most 50.
    public var references: [BriefReference]
    /// File names of `moods/` (`isMoodImageName`), at most 40, each once.
    public var moodImages: [String]
    /// Fields of the Brief this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        logline: String = "", themes: [BriefTheme] = [], toneKeywords: [String] = [],
        references: [BriefReference] = [], moodImages: [String] = [], extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.logline = logline
        self.themes = themes
        self.toneKeywords = toneKeywords
        self.references = references
        self.moodImages = moodImages
        self.extra = extra
    }

    static let known = ["logline", "themes", "toneKeywords", "references", "moodImages"]

    static func parse(_ value: JSONValue?) -> ProjectBrief {
        let rec = Rec(value)
        var brief = ProjectBrief()
        brief.logline = jsPrefix(rec.string("logline") ?? "", 1_000)
        brief.themes = objectCandidates(rec["themes"], limit: 50).map {
            BriefTheme(
                title: jsPrefix($0.string("title") ?? "", 120), text: jsPrefix($0.string("text") ?? "", 1_000))
        }
        if let raw = rec["toneKeywords"]?.arrayValue {
            var claimed = Set<ExactString>()
            for candidate in raw.prefix(40) {
                guard let text = candidate.stringValue else { continue }
                let keyword = sanitizeLine(text, limit: 40)
                if keyword.isEmpty || !claimed.insert(ExactString(value: foldDiacritics(keyword))).inserted { continue }
                brief.toneKeywords.append(keyword)
            }
        }
        brief.references = objectCandidates(rec["references"], limit: 50).map {
            BriefReference(
                title: jsPrefix($0.string("title") ?? "", 200), year: jsPrefix($0.string("year") ?? "", 20),
                note: jsPrefix($0.string("note") ?? "", 500))
        }
        if let raw = rec["moodImages"]?.arrayValue {
            var claimed = Set<ExactString>()
            for candidate in raw.prefix(40) {
                guard let name = candidate.stringValue, isMoodImageName(name),
                    claimed.insert(ExactString(value: name)).inserted
                else { continue }
                brief.moodImages.append(name)
            }
        }
        brief.extra = rec.extra(known: known)
        return brief
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("logline", .string(logline)),
                (
                    "themes",
                    .array(themes.map { .object(map([("title", .string($0.title)), ("text", .string($0.text))])) })
                ),
                ("toneKeywords", jsonStrings(toneKeywords)),
                (
                    "references",
                    .array(
                        references.map {
                            .object(
                                map([("title", .string($0.title)), ("year", .string($0.year)), ("note", .string($0.note))]))
                        })
                ),
                ("moodImages", jsonStrings(moodImages)),
            ], extra: extra)
    }
}

/// The note of one collection (a subfolder of the project folder).
public struct CollectionNote: Equatable, Sendable {
    /// At most 4 000 units, newlines kept.
    public var note: String
    /// What the collection is ("feature", "episodes"), at most 60 units.
    public var format: String
    /// Fields of the value this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(note: String = "", format: String = "", extra: OrderedMap<JSONValue> = OrderedMap()) {
        self.note = note
        self.format = format
        self.extra = extra
    }

    static let known = ["note", "format"]

    func toJSON() -> JSONValue {
        jsonObject([("note", .string(note)), ("format", .string(format))], extra: extra)
    }
}

/// The switches of "What the assistant sees": which parts of the project reach a model.
public struct ContextSwitches: Equatable, Sendable {
    public var brief = true
    public var world = true
    public var sheets = true
    public var canon = true
    public var ideas = true
    /// Parts this version does not know, kept verbatim (any JSON value).
    public var extra = OrderedMap<JSONValue>()

    public init() {}

    static let known = ["brief", "world", "sheets", "canon", "ideas"]

    static func parse(_ value: JSONValue?) -> ContextSwitches {
        let rec = Rec(value)
        var s = ContextSwitches()
        if let v = rec.bool("brief") { s.brief = v }
        if let v = rec.bool("world") { s.world = v }
        if let v = rec.bool("sheets") { s.sheets = v }
        if let v = rec.bool("canon") { s.canon = v }
        if let v = rec.bool("ideas") { s.ideas = v }
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("brief", .bool(brief)), ("world", .bool(world)), ("sheets", .bool(sheets)),
                ("canon", .bool(canon)), ("ideas", .bool(ideas)),
            ], extra: extra)
    }
}

/// `manifest.json`.
public struct ManifestFile: Equatable, Sendable, Codable {
    /// Whitespace collapsed, trimmed, at most 120 units.
    public var name: String
    public var brief: ProjectBrief
    /// Keyed by collection folder name (`isCollectionFolderName`), at most 100.
    public var collections: OrderedMap<CollectionNote>
    public var context: ContextSwitches
    /// The project assistant's memory: any JSON object, kept verbatim (this version does not read it).
    public var assistant: OrderedMap<JSONValue>
    /// Fields of the root this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        name: String = "", brief: ProjectBrief = ProjectBrief(), collections: OrderedMap<CollectionNote> = OrderedMap(),
        context: ContextSwitches = ContextSwitches(), assistant: OrderedMap<JSONValue> = OrderedMap(),
        extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.name = name
        self.brief = brief
        self.collections = collections
        self.context = context
        self.assistant = assistant
        self.extra = extra
    }

    static let known = ["format", "name", "brief", "collections", "context", "assistant"]

    /// Reads and sanitises a file. Throws `CompanionError`: `unreadable`, `invalidFormat`, and
    /// `newerFormat(n)` (the project must then stay untouched on disk).
    public init(decoding text: String) throws {
        let root = Rec(map: try projectRoot(text))
        self.init()
        name = sanitizeLine(root.string("name") ?? "", limit: 120)
        brief = ProjectBrief.parse(root["brief"])
        if let raw = root["collections"]?.objectValue {
            for (key, value) in raw.entries.prefix(100) {
                guard isCollectionFolderName(key), isObjectLike(value) else { continue }
                let rec = Rec(value)
                collections[key] = CollectionNote(
                    note: jsPrefix(rec.string("note") ?? "", 4_000), format: jsPrefix(rec.string("format") ?? "", 60),
                    extra: rec.extra(known: CollectionNote.known))
            }
        }
        context = ContextSwitches.parse(root["context"])
        assistant = root["assistant"]?.objectValue ?? OrderedMap()
        extra = root.extra(known: Self.known)
    }

    public func toJSON() -> JSONValue {
        var notes = OrderedMap<JSONValue>()
        for (key, note) in collections.entries { notes[key] = note.toJSON() }
        return jsonObject(
            [
                ("format", jsonNumber(projectFormatVersion)), ("name", .string(name)), ("brief", brief.toJSON()),
                ("collections", .object(notes)), ("context", context.toJSON()), ("assistant", .object(assistant)),
            ], extra: extra)
    }

    /// Sorted keys, two-space indentation, trailing newline.
    public func encoded() -> String { toJSON().encoded() }

    public init(from decoder: any Decoder) throws {
        let value = try JSONValue(from: decoder)
        try self.init(decoding: value.encoded())
    }

    public func encode(to encoder: any Encoder) throws { try toJSON().encode(to: encoder) }
}
