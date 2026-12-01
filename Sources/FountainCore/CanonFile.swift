import Foundation

// `canon.json` of a `.fountainproject` folder (docs/FORMAT.md): the facts the author accepted from the
// scripts, each with its sources, and the cache of pending proposals.

/// The `field` values a canon fact or proposal may name: the field keys of every kind of sheet (the
/// file does not know the sheet's kind, so the union is accepted), then `fact` for a fact that is not a
/// field of a sheet.
public let canonFieldKeys: [String] = {
    var keys: [String] = []
    for kind in BibleEntryKind.allCases {
        for key in kind.fields where !keys.contains(key) { keys.append(key) }
    }
    return keys + ["fact"]
}()

/// Whether `value` is one of `canonFieldKeys`.
public func isCanonField(_ value: String?) -> Bool {
    guard let value else { return false }
    return canonFieldKeys.contains { exactlyEqual($0, value) }
}

/// A fact the author accepted.
public struct CanonFact: Equatable, Sendable {
    public var id: String
    /// Id of the sheet the fact is about (not checked against the bible: the UI reports a dangling one).
    public var sheet: String
    /// One of `canonFieldKeys`.
    public var field: String
    /// The statement, at most 4 000 units, newlines kept; never empty.
    public var text: String
    /// At most 20.
    public var sources: [SourceRef]
    /// Epoch milliseconds.
    public var acceptedAt: Double
    /// Fields of the fact this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        id: String, sheet: String, field: String, text: String, sources: [SourceRef] = [], acceptedAt: Double = 0,
        extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.id = id
        self.sheet = sheet
        self.field = field
        self.text = text
        self.sources = sources
        self.acceptedAt = acceptedAt
        self.extra = extra
    }

    static let known = ["id", "sheet", "field", "text", "sources", "acceptedAt"]

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("id", .string(id)), ("sheet", .string(sheet)), ("field", .string(field)), ("text", .string(text)),
                ("sources", SourceRef.toJSON(sources)), ("acceptedAt", .number(acceptedAt)),
            ], extra: extra)
    }
}

/// A fact the assistant proposes and the author has not decided on yet. Part of a cache: unknown
/// fields are not kept.
public struct CanonProposal: Equatable, Sendable {
    public var id: String
    /// The name of the sheet the proposal is about (the sheet may not exist yet), at most 120 units.
    public var sheetName: String
    /// One of `canonFieldKeys`.
    public var field: String
    /// At most 4 000 units, never empty.
    public var text: String
    /// At most 20.
    public var sources: [SourceRef]
    /// Id of the accepted fact this proposal contradicts, or nil.
    public var conflictsWith: String?

    public init(
        id: String, sheetName: String, field: String, text: String, sources: [SourceRef] = [],
        conflictsWith: String? = nil
    ) {
        self.id = id
        self.sheetName = sheetName
        self.field = field
        self.text = text
        self.sources = sources
        self.conflictsWith = conflictsWith
    }

    func toJSON() -> JSONValue {
        .object(
            map([
                ("id", .string(id)), ("sheetName", .string(sheetName)), ("field", .string(field)),
                ("text", .string(text)), ("sources", SourceRef.toJSON(sources)),
                ("conflictsWith", conflictsWith.map { .string($0) } ?? .null),
            ]))
    }
}

/// The pending proposals, the date of the last analysis and what the author rejected (so that a
/// re-run does not propose it again). A cache like the assistant's findings: nothing beyond this
/// schema is kept.
public struct CanonProposals: Equatable, Sendable {
    /// At most 500.
    public var items: [CanonProposal]
    /// Epoch milliseconds of the last analysis, or nil.
    public var analyzedAt: Double?
    /// Keys of rejected proposals, each at most 200 units, at most 5 000.
    public var rejected: [String]

    public init(items: [CanonProposal] = [], analyzedAt: Double? = nil, rejected: [String] = []) {
        self.items = items
        self.analyzedAt = analyzedAt
        self.rejected = rejected
    }

    static func parse(_ value: JSONValue?) -> CanonProposals {
        let rec = Rec(value)
        var out = CanonProposals()
        var ids = IdClaims()
        for item in objectCandidates(rec["items"], limit: 500) {
            guard let id = ids.claim(item), let field = item.string("field"), isCanonField(field),
                let rawName = item.string("sheetName"), let text = item.string("text")
            else { continue }
            let sheetName = sanitizeBibleName(rawName)
            let statement = jsPrefix(text, ProjectLimit.text)
            if sheetName.isEmpty || statement.isEmpty { continue }
            let conflict = item.string("conflictsWith").flatMap { isCompanionId($0) ? $0 : nil }
            out.items.append(
                CanonProposal(
                    id: id, sheetName: sheetName, field: field, text: statement,
                    sources: SourceRef.parseList(item["sources"]), conflictsWith: conflict))
        }
        out.analyzedAt = rec.finite("analyzedAt")
        if let raw = rec["rejected"]?.arrayValue {
            for candidate in raw.prefix(5_000) {
                guard let key = candidate.stringValue else { continue }
                let cut = jsPrefix(key, 200)
                if !cut.isEmpty { out.rejected.append(cut) }
            }
        }
        return out
    }

    func toJSON() -> JSONValue {
        .object(
            map([
                ("items", .array(items.map { $0.toJSON() })), ("analyzedAt", jsonOptionalNumber(analyzedAt)),
                ("rejected", jsonStrings(rejected)),
            ]))
    }
}

/// `canon.json`.
public struct CanonFile: Equatable, Sendable, Codable {
    /// At most 5 000, in the order they were accepted.
    public var facts: [CanonFact]
    public var proposals: CanonProposals
    /// Fields of the root this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        facts: [CanonFact] = [], proposals: CanonProposals = CanonProposals(), extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.facts = facts
        self.proposals = proposals
        self.extra = extra
    }

    static let known = ["format", "facts", "proposals"]

    /// Reads and sanitises a file. Throws `CompanionError` like the other files of the project.
    public init(decoding text: String) throws {
        let root = Rec(map: try projectRoot(text))
        self.init()
        var ids = IdClaims()
        for rec in objectCandidates(root["facts"], limit: 5_000) {
            guard let id = ids.claim(rec), let sheet = rec.string("sheet"), isCompanionId(sheet),
                let field = rec.string("field"), isCanonField(field), let statement = rec.string("text")
            else { continue }
            let cut = jsPrefix(statement, ProjectLimit.text)
            if cut.isEmpty { continue }
            facts.append(
                CanonFact(
                    id: id, sheet: sheet, field: field, text: cut, sources: SourceRef.parseList(rec["sources"]),
                    acceptedAt: rec.finite("acceptedAt") ?? 0, extra: rec.extra(known: CanonFact.known)))
        }
        proposals = CanonProposals.parse(root["proposals"])
        extra = root.extra(known: Self.known)
    }

    public func toJSON() -> JSONValue {
        jsonObject(
            [
                ("format", jsonNumber(projectFormatVersion)), ("facts", .array(facts.map { $0.toJSON() })),
                ("proposals", proposals.toJSON()),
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
