import Foundation

// `world.json` of a `.fountainproject` folder (docs/FORMAT.md): the rules of the universe and its
// chronology. No glossary: a glossary term is a `concept` sheet of the bible (plan I-P3).

/// A rule of the universe ("no one can lie to the signal"). The one home of world rules: the Brief only
/// links here.
public struct WorldRule: Equatable, Sendable {
    public var id: String
    /// At most 1 000 units, newlines kept.
    public var text: String
    /// Fields of the rule this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(id: String, text: String = "", extra: OrderedMap<JSONValue> = OrderedMap()) {
        self.id = id
        self.text = text
        self.extra = extra
    }

    static let known = ["id", "text"]

    func toJSON() -> JSONValue { jsonObject([("id", .string(id)), ("text", .string(text))], extra: extra) }
}

/// An event of the chronology (story order).
public struct WorldEvent: Equatable, Sendable {
    public var id: String
    /// The date or era as the author writes it ("1987", "Year 3"), at most 60 units.
    public var label: String
    /// At most 200 units.
    public var title: String
    /// At most 4 000 units, newlines kept.
    public var text: String
    /// Sheet ids, at most 50, each once. Not checked against the bible (the UI reports a dangling one).
    public var sheets: [String]
    /// Passages of the scripts that show the event, at most 20.
    public var sources: [SourceRef]
    /// Fields of the event this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        id: String, label: String = "", title: String = "", text: String = "", sheets: [String] = [],
        sources: [SourceRef] = [], extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.id = id
        self.label = label
        self.title = title
        self.text = text
        self.sheets = sheets
        self.sources = sources
        self.extra = extra
    }

    static let known = ["id", "label", "title", "text", "sheets", "sources"]

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("id", .string(id)), ("label", .string(label)), ("title", .string(title)), ("text", .string(text)),
                ("sheets", jsonStrings(sheets)), ("sources", SourceRef.toJSON(sources)),
            ], extra: extra)
    }
}

/// `world.json`.
public struct WorldFile: Equatable, Sendable, Codable {
    /// At most 200, in the author's order (the file order is the model's order).
    public var rules: [WorldRule]
    /// At most 500, in story order.
    public var events: [WorldEvent]
    /// Fields of the root this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(rules: [WorldRule] = [], events: [WorldEvent] = [], extra: OrderedMap<JSONValue> = OrderedMap()) {
        self.rules = rules
        self.events = events
        self.extra = extra
    }

    static let known = ["format", "rules", "events"]

    /// Reads and sanitises a file. Throws `CompanionError` like the other files of the project.
    public init(decoding text: String) throws {
        let root = Rec(map: try projectRoot(text))
        self.init()
        var ruleIds = IdClaims()
        for rec in objectCandidates(root["rules"], limit: 200) {
            guard let id = ruleIds.claim(rec) else { continue }
            rules.append(
                WorldRule(id: id, text: jsPrefix(rec.string("text") ?? "", 1_000), extra: rec.extra(known: WorldRule.known)))
        }
        var eventIds = IdClaims()
        for rec in objectCandidates(root["events"], limit: 500) {
            guard let id = eventIds.claim(rec) else { continue }
            events.append(
                WorldEvent(
                    id: id, label: jsPrefix(rec.string("label") ?? "", 60), title: jsPrefix(rec.string("title") ?? "", 200),
                    text: jsPrefix(rec.string("text") ?? "", ProjectLimit.text), sheets: parseSheetIds(rec["sheets"]),
                    sources: SourceRef.parseList(rec["sources"]), extra: rec.extra(known: WorldEvent.known)))
        }
        extra = root.extra(known: Self.known)
    }

    public func toJSON() -> JSONValue {
        jsonObject(
            [
                ("format", jsonNumber(projectFormatVersion)), ("rules", .array(rules.map { $0.toJSON() })),
                ("events", .array(events.map { $0.toJSON() })),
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
