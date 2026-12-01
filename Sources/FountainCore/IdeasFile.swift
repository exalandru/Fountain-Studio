import Foundation

// `ideas.json` of a `.fountainproject` folder (docs/FORMAT.md): the cards of the Ideas board and the
// cache of the sparring partner's answers.

public enum IdeaKind: String, Sendable, CaseIterable { case idea, whatIf, question }

/// One card of the Ideas board.
public struct IdeaCard: Equatable, Sendable {
    public var id: String
    public var kind: IdeaKind
    /// At most 4 000 units, newlines kept.
    public var text: String
    /// Sheet ids, at most 50, each once. Not checked against the bible.
    public var sheets: [String]
    /// A collection folder name (`isCollectionFolderName`), or nil.
    public var collection: String?
    /// Position in its column; an integer in -1 000 000 000...1 000 000 000, default 0.
    public var order: Int
    /// Epoch milliseconds, default 0.
    public var createdAt: Double
    public var updatedAt: Double
    /// Fields of the card this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        id: String, kind: IdeaKind, text: String = "", sheets: [String] = [], collection: String? = nil, order: Int = 0,
        createdAt: Double = 0, updatedAt: Double = 0, extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.sheets = sheets
        self.collection = collection
        self.order = order
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.extra = extra
    }

    static let known = ["id", "kind", "text", "sheets", "collection", "order", "createdAt", "updatedAt"]

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("id", .string(id)), ("kind", .string(kind.rawValue)), ("text", .string(text)),
                ("sheets", jsonStrings(sheets)), ("collection", collection.map { .string($0) } ?? .null),
                ("order", jsonNumber(order)), ("createdAt", .number(createdAt)), ("updatedAt", .number(updatedAt)),
            ], extra: extra)
    }
}

/// The longest sparring item: one line, no prose. A longer item is dropped, never cut.
public let maxSparringItemLength = 300

/// One line of the sparring partner: a question, a contradiction or an option.
public struct SparringItem: Equatable, Sendable {
    /// At most `maxSparringItemLength` units, never empty.
    public var text: String
    /// At most 20.
    public var sources: [SourceRef]

    public init(text: String, sources: [SourceRef] = []) {
        self.text = text
        self.sources = sources
    }

    func toJSON() -> JSONValue {
        .object(map([("text", .string(text)), ("sources", SourceRef.toJSON(sources))]))
    }
}

/// One list of the sparring partner and the date it was produced.
public struct SparringList: Equatable, Sendable {
    /// At most 50 items; an item longer than 300 units (or empty, or not an object) is dropped.
    public var items: [SparringItem]
    /// Epoch milliseconds, or nil.
    public var analyzedAt: Double?

    public init(items: [SparringItem] = [], analyzedAt: Double? = nil) {
        self.items = items
        self.analyzedAt = analyzedAt
    }

    static func parse(_ value: JSONValue?) -> SparringList {
        let rec = Rec(value)
        var list = SparringList()
        for item in objectCandidates(rec["items"], limit: 50) {
            guard let text = item.string("text"), !text.isEmpty, text.utf16.count <= maxSparringItemLength else {
                continue
            }
            list.items.append(SparringItem(text: text, sources: SourceRef.parseList(item["sources"])))
        }
        list.analyzedAt = rec.finite("analyzedAt")
        return list
    }

    func toJSON() -> JSONValue {
        .object(map([("items", .array(items.map { $0.toJSON() })), ("analyzedAt", jsonOptionalNumber(analyzedAt))]))
    }
}

/// What the sparring partner said about one card.
public struct SparringEntry: Equatable, Sendable {
    public var questions: SparringList
    public var contradictions: SparringList
    public var options: SparringList

    public init(
        questions: SparringList = SparringList(), contradictions: SparringList = SparringList(),
        options: SparringList = SparringList()
    ) {
        self.questions = questions
        self.contradictions = contradictions
        self.options = options
    }

    func toJSON() -> JSONValue {
        .object(
            map([
                ("questions", questions.toJSON()), ("contradictions", contradictions.toJSON()),
                ("options", options.toJSON()),
            ]))
    }
}

/// `ideas.json`.
public struct IdeasFile: Equatable, Sendable, Codable {
    /// At most 2 000, in file order.
    public var cards: [IdeaCard]
    /// Keyed by card id (a valid id; the card may not exist, the UI reports it), at most 2 000. A
    /// cache: nothing beyond this schema is kept.
    public var sparring: OrderedMap<SparringEntry>
    /// Fields of the root this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        cards: [IdeaCard] = [], sparring: OrderedMap<SparringEntry> = OrderedMap(),
        extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.cards = cards
        self.sparring = sparring
        self.extra = extra
    }

    static let known = ["format", "cards", "sparring"]

    /// Reads and sanitises a file. Throws `CompanionError` like the other files of the project.
    public init(decoding text: String) throws {
        let root = Rec(map: try projectRoot(text))
        self.init()
        var ids = IdClaims()
        for rec in objectCandidates(root["cards"], limit: 2_000) {
            guard let id = ids.claim(rec), let kind = rec.string("kind").flatMap(IdeaKind.init(rawValue:)) else {
                continue
            }
            cards.append(
                IdeaCard(
                    id: id, kind: kind, text: jsPrefix(rec.string("text") ?? "", ProjectLimit.text),
                    sheets: parseSheetIds(rec["sheets"]),
                    collection: rec.string("collection").flatMap { isCollectionFolderName($0) ? $0 : nil },
                    order: clampedInt(rec.number("order"), fallback: 0, min: -1_000_000_000, max: 1_000_000_000),
                    createdAt: rec.finite("createdAt") ?? 0, updatedAt: rec.finite("updatedAt") ?? 0,
                    extra: rec.extra(known: IdeaCard.known)))
        }
        if let raw = root["sparring"]?.objectValue {
            for (key, value) in raw.entries.prefix(2_000) {
                guard isCompanionId(key), isObjectLike(value) else { continue }
                let rec = Rec(value)
                sparring[key] = SparringEntry(
                    questions: SparringList.parse(rec["questions"]),
                    contradictions: SparringList.parse(rec["contradictions"]),
                    options: SparringList.parse(rec["options"]))
            }
        }
        extra = root.extra(known: Self.known)
    }

    public func toJSON() -> JSONValue {
        var cache = OrderedMap<JSONValue>()
        for (key, entry) in sparring.entries { cache[key] = entry.toJSON() }
        return jsonObject(
            [
                ("format", jsonNumber(projectFormatVersion)), ("cards", .array(cards.map { $0.toJSON() })),
                ("sparring", .object(cache)),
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
