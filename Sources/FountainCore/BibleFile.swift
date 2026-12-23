import Foundation

// `bible.json` of the companion folder (docs/FORMAT.md): the script bible's sheets. Validation
// rules are those of `parseBible` (src/shared/bible/index.ts). Portraits live in `bible/` and
// are referenced by file name only.

public enum BibleEntryKind: String, Sendable, CaseIterable {
    case character, location, object, concept

    /// The prose fields a sheet of this kind offers, in display order (`BIBLE_FIELDS`).
    public var fields: [String] {
        switch self {
        case .character: return ["role", "wants", "fears", "arc", "voice", "background"]
        case .location: return ["atmosphere", "meaning", "history"]
        case .object: return ["significance", "history"]
        case .concept: return ["definition", "rules"]
        }
    }
}

public let maxBibleEntries = 500
public let maxBibleNameLength = 120
public let maxBibleAliases = 50
public let maxBibleFieldLength = 4_000

/// `sanitizeBibleName`: whitespace collapsed, trimmed, at most 120 UTF-16 units.
public func sanitizeBibleName(_ value: String) -> String {
    jsPrefix(collapseSpaces(value), maxBibleNameLength)
}

/// `sanitizeBibleField`: at most 4 000 UTF-16 units, newlines kept.
public func sanitizeBibleField(_ value: String) -> String { jsPrefix(value, maxBibleFieldLength) }

/// `isBibleId`.
public func isBibleId(_ value: String?) -> Bool { isCompanionId(value) }

/// Picture formats of the `bible/` folder. WebP is accepted because the Electron build wrote
/// nothing else (the importer keeps those files as they are).
public let bibleImageExtensions = ["png", "heic", "webp"]

/// The picture file name of a sheet: its id and an accepted extension, nothing else. Never a
/// path, never anything the author typed.
public func bibleImageName(id: String, ext: String) -> String { "\(id).\(ext)" }

/// Whether `image` is a valid picture reference of the sheet `id`.
public func isBibleImageName(_ image: String, id: String) -> Bool {
    bibleImageExtensions.contains { exactlyEqual(image, bibleImageName(id: id, ext: $0)) }
}

/// The current major version of `bible.json`. It was equal to `companionFormatVersion` until the script
/// companion went to format 2 (`script.json`); it is its own constant and does not follow it.
public let bibleFormatVersion = 1

public let maxReadingVoices = 8

/// Reading voices by speech provider: `{ "mistral": "<voice id>" }`. Non-strings, empty or over-long values are dropped.
func parseReadingVoices(_ value: JSONValue?) -> OrderedMap<String> {
    var out = OrderedMap<String>()
    for (provider, voice) in (value?.objectValue ?? OrderedMap()).entries {
        guard out.count < maxReadingVoices, !provider.isEmpty, provider.utf16.count <= 40,
            let id = voice.stringValue, !id.isEmpty, id.utf16.count <= 200
        else { continue }
        out[provider] = id
    }
    return out
}

func readingVoicesJSON(_ voices: OrderedMap<String>) -> JSONValue {
    var out = OrderedMap<JSONValue>()
    for (provider, voice) in voices.entries { out[provider] = .string(voice) }
    return .object(out)
}

public let maxBibleRelations = 50
public let maxBibleRelationLength = 300

/// A link from one sheet to another ("sister of", "betrays"): the id of the other sheet and a short
/// text. The target is NOT checked against the bible here (a deleted sheet leaves a dangling relation
/// the UI reports); only a relation to the sheet itself and a repeated target are dropped.
public struct BibleRelation: Equatable, Sendable {
    public var target: String
    /// At most 300 UTF-16 units.
    public var text: String
    /// Fields of the relation this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(target: String, text: String = "", extra: OrderedMap<JSONValue> = OrderedMap()) {
        self.target = target
        self.text = text
        self.extra = extra
    }

    static let known = ["target", "text"]

    func toJSON() -> JSONValue {
        jsonObject([("target", .string(target)), ("text", .string(text))], extra: extra)
    }

    /// At most the first 50 candidates; non-objects, invalid or repeated targets and the sheet's own
    /// id are dropped.
    static func parseList(_ value: JSONValue?, ownerId: String) -> [BibleRelation] {
        guard let raw = value?.arrayValue else { return [] }
        var seen: Set<ExactString> = [ExactString(value: ownerId)]
        var out: [BibleRelation] = []
        for candidate in raw.prefix(maxBibleRelations) {
            guard isObjectLike(candidate) else { continue }
            let rec = Rec(candidate)
            guard let target = rec.string("target"), isBibleId(target),
                seen.insert(ExactString(value: target)).inserted
            else { continue }
            out.append(
                BibleRelation(
                    target: target, text: jsPrefix(rec.string("text") ?? "", maxBibleRelationLength),
                    extra: rec.extra(known: known)))
        }
        return out
    }
}

/// One sheet of the bible.
public struct BibleEntry: Equatable, Sendable {
    public var id: String
    public var kind: BibleEntryKind
    public var name: String
    /// Other names in the screenplay the sheet also covers (at most 50, folded-unique, never the
    /// sheet's own name).
    public var aliases: [String]
    /// File name inside `bible/`, or nil.
    public var image: String?
    /// Prose only, keyed by the ids in `kind.fields`. Unknown keys are not kept.
    public var fields: OrderedMap<String>
    /// Epoch milliseconds of the last AI draft into this sheet.
    public var draftedAt: Double?
    public var updatedAt: Double
    /// Links to other sheets (at most 50). Written only when not empty; read by `BibleFile` only (the
    /// Electron importer keeps a `relations` field of an old file as an unknown one).
    public var relations: [BibleRelation]
    /// The voice that reads this character aloud, per speech provider. Written only when one was chosen; read by
    /// `BibleFile` only, like `relations`.
    public var readingVoices = OrderedMap<String>()
    /// Fields of the entry this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        id: String, kind: BibleEntryKind, name: String, aliases: [String] = [], image: String? = nil,
        fields: OrderedMap<String> = OrderedMap(), draftedAt: Double? = nil, updatedAt: Double = 0,
        relations: [BibleRelation] = [], extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.relations = relations
        self.id = id
        self.kind = kind
        self.name = name
        self.aliases = aliases
        self.image = image
        self.fields = fields
        self.draftedAt = draftedAt
        self.updatedAt = updatedAt
        self.extra = extra
    }

    static let known = ["id", "kind", "name", "aliases", "image", "fields", "draftedAt", "updatedAt"]
    static let knownWithRelations = known + ["relations", "readingVoices"]

    func toJSON() -> JSONValue {
        var prose = OrderedMap<JSONValue>()
        for (key, value) in fields.entries { prose[key] = .string(value) }
        var pairs: [(String, JSONValue)] = [
            ("id", .string(id)), ("kind", .string(kind.rawValue)), ("name", .string(name)),
            ("aliases", .array(aliases.map { .string($0) })),
            ("image", image.map { .string($0) } ?? .null), ("fields", .object(prose)),
            ("draftedAt", jsonOptionalNumber(draftedAt)), ("updatedAt", .number(updatedAt)),
        ]
        if !relations.isEmpty { pairs.append(("relations", .array(relations.map { $0.toJSON() }))) }
        if !readingVoices.isEmpty { pairs.append(("readingVoices", readingVoicesJSON(readingVoices))) }
        return jsonObject(pairs, extra: extra)
    }
}

/// What the reading of a bible dropped, for the Electron importer's report.
struct BibleReadNotes {
    var droppedEntries = 0
    /// Paths such as `entries[3].mood` or `entries[3].fields.invented`.
    var unknownFields: [String] = []
    var droppedAliases: [(id: String, count: Int)] = []
    var ignoredImages: [(id: String, value: String)] = []
}

/// Reads the `entries` array with the rules of `parseBible`. `isImageValid` is the only rule
/// that differs between the Electron file and the companion folder.
func parseBibleEntries(
    _ value: JSONValue?, keepsUnknownFields: Bool, readsRelations: Bool = false,
    isImageValid: (String, String) -> Bool, notes: inout BibleReadNotes
) -> [BibleEntry] {
    guard let raw = value?.arrayValue else { return [] }
    var seen = Set<ExactString>()
    var entries: [BibleEntry] = []
    notes.droppedEntries += max(0, raw.count - maxBibleEntries)

    for (position, candidate) in raw.prefix(maxBibleEntries).enumerated() {
        guard isObjectLike(candidate) else { notes.droppedEntries += 1; continue }
        let entry = Rec(candidate)
        guard let id = entry.string("id"), isBibleId(id) else { notes.droppedEntries += 1; continue }
        // The id is claimed before the other checks: an invalid entry hides a later valid
        // entry with the same id (as in the TypeScript).
        guard seen.insert(ExactString(value: id)).inserted else { notes.droppedEntries += 1; continue }
        guard let kind = entry.string("kind").flatMap(BibleEntryKind.init(rawValue:)) else {
            notes.droppedEntries += 1
            continue
        }
        guard let rawName = entry.string("name") else { notes.droppedEntries += 1; continue }
        let name = sanitizeBibleName(rawName)
        if name.isEmpty { notes.droppedEntries += 1; continue }

        var fields = OrderedMap<String>()
        if isObjectLike(entry["fields"]) {
            let rawFields = Rec(entry["fields"])
            for key in kind.fields {
                if let text = rawFields.string(key) { fields[key] = sanitizeBibleField(text) }
            }
            for key in rawFields.extra(known: kind.fields).keys {
                notes.unknownFields.append("entries[\(position)].fields.\(key)")
            }
        }

        var aliases: [String] = []
        var claimed: Set<ExactString> = [ExactString(value: foldDiacritics(name))]
        if let rawAliases = entry["aliases"]?.arrayValue {
            for candidate in rawAliases.prefix(maxBibleAliases) {
                guard let text = candidate.stringValue else { continue }
                let alias = sanitizeBibleName(text)
                if alias.isEmpty { continue }
                if !claimed.insert(ExactString(value: foldDiacritics(alias))).inserted { continue }
                aliases.append(alias)
            }
            let lost = rawAliases.count - aliases.count
            if lost > 0 { notes.droppedAliases.append((id: id, count: lost)) }
        }

        var image: String?
        if let text = entry["image"]?.stringValue {
            if isImageValid(text, id) { image = text } else { notes.ignoredImages.append((id: id, value: text)) }
        }

        let extra = entry.extra(known: readsRelations ? BibleEntry.knownWithRelations : BibleEntry.known)
        for key in extra.keys { notes.unknownFields.append("entries[\(position)].\(key)") }
        var added = BibleEntry(
                id: id, kind: kind, name: name, aliases: aliases, image: image, fields: fields,
                draftedAt: entry.finite("draftedAt"), updatedAt: entry.finite("updatedAt") ?? 0,
                relations: readsRelations ? BibleRelation.parseList(entry["relations"], ownerId: id) : [],
                extra: keepsUnknownFields ? extra : OrderedMap())
        if readsRelations { added.readingVoices = parseReadingVoices(entry["readingVoices"]) }
        entries.append(added)
    }
    return entries
}

public let maxBibleMigrated = 1_000

/// One companion bible a migration already merged into this (project) bible: the script's path below the project
/// root and the SHA-256 (64 lowercase hex) of that companion `bible.json`'s exact bytes. A companion bible whose
/// hash is recorded is never merged again; its leftover files are removed lazily.
public struct BibleMigrationRecord: Equatable, Sendable, Hashable {
    public var script: String
    public var sha256: String

    public init(script: String, sha256: String) {
        self.script = script
        self.sha256 = sha256
    }

    /// 64 lowercase hexadecimal digits.
    public static func isSHA256(_ value: String) -> Bool {
        let u = Array(value.utf8)
        return u.count == 64 && u.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    func toJSON() -> JSONValue {
        .object(map([("script", .string(script)), ("sha256", .string(sha256))]))
    }

    /// At most the first 1 000 candidates; non-objects, invalid paths or hashes and repeats are dropped.
    static func parseList(_ value: JSONValue?) -> [BibleMigrationRecord] {
        guard let raw = value?.arrayValue else { return [] }
        var seen = Set<BibleMigrationRecord>()
        var out: [BibleMigrationRecord] = []
        for candidate in raw.prefix(maxBibleMigrated) {
            guard isObjectLike(candidate) else { continue }
            let rec = Rec(candidate)
            guard let script = rec.string("script"), isProjectScriptPath(script),
                let sha = rec.string("sha256"), isSHA256(sha)
            else { continue }
            let record = BibleMigrationRecord(script: script, sha256: sha)
            if seen.insert(record).inserted { out.append(record) }
        }
        return out
    }
}

/// `bible.json`.
public struct BibleFile: Equatable, Sendable, Codable {
    public var entries: [BibleEntry]
    /// The companion bibles already merged in (project bible only), at most 1 000. Absent from the bytes when empty.
    public var migrated: [BibleMigrationRecord]
    /// Fields of the root this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        entries: [BibleEntry] = [], migrated: [BibleMigrationRecord] = [], extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.entries = entries
        self.migrated = migrated
        self.extra = extra
    }

    static let known = ["format", "entries", "migrated"]

    /// Reads and sanitises a file. Malformed entries are dropped and the sound ones kept; a
    /// missing or invalid `entries` reads as an empty bible. A newer `format` throws
    /// `CompanionError.newerFormat`: the bible must then stay untouched on disk.
    public init(decoding text: String) throws {
        let root = Rec(map: try companionRoot(text, current: bibleFormatVersion))
        var notes = BibleReadNotes()
        entries = parseBibleEntries(
            root["entries"], keepsUnknownFields: true, readsRelations: true,
            isImageValid: { isBibleImageName($0, id: $1) }, notes: &notes)
        migrated = BibleMigrationRecord.parseList(root["migrated"])
        extra = root.extra(known: Self.known)
    }

    public func toJSON() -> JSONValue {
        var pairs: [(String, JSONValue)] = [
            ("format", jsonNumber(bibleFormatVersion)), ("entries", .array(entries.map { $0.toJSON() })),
        ]
        if !migrated.isEmpty { pairs.append(("migrated", .array(migrated.prefix(maxBibleMigrated).map { $0.toJSON() }))) }
        return jsonObject(pairs, extra: extra)
    }

    public func encoded() -> String { toJSON().encoded() }

    /// The order the file is written in (stable files diff well): by kind (character, location,
    /// object, concept), then by name with the base-letter collation of `localeCompare` (accents
    /// and case ignored); equal names keep their order.
    public func canonicallyOrdered() -> BibleFile {
        var copy = self
        copy.entries = stableSorted(entries) { a, b in
            let ka = BibleEntryKind.allCases.firstIndex(of: a.kind)!
            let kb = BibleEntryKind.allCases.firstIndex(of: b.kind)!
            if ka != kb { return ka - kb }
            switch a.name.compare(
                b.name, options: [.caseInsensitive, .diacriticInsensitive], range: nil,
                locale: Locale(identifier: "en"))
            {
            case .orderedAscending: return -1
            case .orderedDescending: return 1
            case .orderedSame: return 0
            }
        }
        return copy
    }

    public init(from decoder: any Decoder) throws {
        let value = try JSONValue(from: decoder)
        try self.init(decoding: value.encoded())
    }

    public func encode(to encoder: any Encoder) throws { try toJSON().encode(to: encoder) }
}
