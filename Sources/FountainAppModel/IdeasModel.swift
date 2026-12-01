import FountainCore
import Foundation

// The Ideas board (plan step 9, P6). PURE: the cards of `ideas.json` go in, columns and edits come out. Every edit is a function of
// the file, so that the project session can make it ONE step of the project's undo manager (D-C). A card is an IDEA, not
// script: nothing here writes text into a script except `IdeaScene.stub`, which only RETURNS the edit.

/// The kind segment of the header (mockup `All · Ideas · What-ifs · Questions`).
public enum IdeaKindFilter: String, Sendable, CaseIterable {
    case all, idea, whatIf, question

    public var kinds: [IdeaKind] {
        switch self {
        case .all: return IdeaKind.allCases
        case .idea: return [.idea]
        case .whatIf: return [.whatIf]
        case .question: return [.question]
        }
    }
}

/// Where a dragged card lands in a column.
public enum IdeaSlot: Equatable, Sendable {
    case before(String)
    case after(String)
    case end
}

public extension IdeaKind {
    var titleKey: String { "ideas.kind." + rawValue }
}

public enum IdeasBoard {
    /// The cards of one column in the author's order (`order`, then file order), optionally only those tagged with `collection`.
    public static func column(_ file: IdeasFile, kind: IdeaKind, collection: String? = nil) -> [IdeaCard] {
        file.cards.enumerated()
            .filter { $0.element.kind == kind && (collection == nil || $0.element.collection == collection) }
            .sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }
            .map(\.element)
    }

    /// The cards the header counts: those of the shown kinds (and collection).
    public static func count(_ file: IdeasFile, filter: IdeaKindFilter, collection: String? = nil) -> Int {
        filter.kinds.reduce(0) { $0 + column(file, kind: $1, collection: collection).count }
    }

    /// Where a card dragged to `point` lands: the nearest column by its horizontal span, then the card of that column nearest to
    /// the point (above its middle = before it, below = after it); an empty column, or a point under its last card, = the end.
    /// `columns` are the frames of the columns, `cards` the frames of the cards on screen (in one coordinate space).
    public static func dropTarget(
        at point: CGPoint, columns: [IdeaKind: CGRect], cards: [IdeaKind: [(id: String, rect: CGRect)]], dragging id: String
    ) -> (kind: IdeaKind, slot: IdeaSlot)? {
        guard let kind = columns.min(by: { distance(from: point.x, to: $0.value) < distance(from: point.x, to: $1.value) })?.key else { return nil }
        let others = (cards[kind] ?? []).filter { $0.id != id }.sorted { $0.rect.minY < $1.rect.minY }
        guard let nearest = others.min(by: { abs(point.y - $0.rect.midY) < abs(point.y - $1.rect.midY) }) else { return (kind, .end) }
        if point.y > others.last!.rect.maxY { return (kind, .end) }
        return (kind, point.y < nearest.rect.midY ? .before(nearest.id) : .after(nearest.id))
    }

    private static func distance(from x: CGFloat, to rect: CGRect) -> CGFloat {
        x < rect.minX ? rect.minX - x : (x > rect.maxX ? x - rect.maxX : 0)
    }
}

public enum IdeaEdits {
    public static func newID() -> String { "idea-" + UUID().uuidString.lowercased() }
    public static func now() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }
    public static let maxCards = 2_000
    public static let maxText = 4_000

    private static func limited(_ text: String, _ limit: Int) -> String {
        text.utf16.count <= limit ? text : String(decoding: Array(text.utf16.prefix(limit)), as: UTF16.self)
    }

    /// A new card at the end of its column. Nil when the board is full.
    @discardableResult
    public static func add(
        _ file: inout IdeasFile, kind: IdeaKind, text: String = "", sheets: [String] = [], collection: String? = nil,
        id: String = newID(), at time: Double = now()
    ) -> String? {
        guard file.cards.count < maxCards else { return nil }
        let last = IdeasBoard.column(file, kind: kind).last?.order
        file.cards.append(
            IdeaCard(
                id: id, kind: kind, text: limited(text, maxText), sheets: sheets, collection: collection,
                order: last.map { min($0 + 1, 1_000_000_000) } ?? 0, createdAt: time, updatedAt: time))
        return id
    }

    /// Edits the text. False when it is unchanged.
    @discardableResult
    public static func setText(_ file: inout IdeasFile, id: String, text: String, at time: Double = now()) -> Bool {
        guard let i = file.cards.firstIndex(where: { $0.id == id }) else { return false }
        let next = limited(text, maxText)
        guard file.cards[i].text != next else { return false }
        file.cards[i].text = next
        file.cards[i].updatedAt = time
        return true
    }

    /// Moves a card to `slot` of the column of `kind` (a different kind = the kind changes). Only the cards whose position
    /// changes are written; `updatedAt` moves only when the KIND changes (a reorder is not an edit of the idea).
    @discardableResult
    public static func move(_ file: inout IdeasFile, id: String, to kind: IdeaKind, slot: IdeaSlot, at time: Double = now()) -> Bool {
        guard let i = file.cards.firstIndex(where: { $0.id == id }) else { return false }
        let before = file.cards
        let from = file.cards[i].kind
        var target = IdeasBoard.column(file, kind: kind).filter { $0.id != id }
        let position: Int
        switch slot {
        case .end: position = target.count
        case .before(let anchor):
            guard let p = target.firstIndex(where: { $0.id == anchor }) else { return false }
            position = p
        case .after(let anchor):
            guard let p = target.firstIndex(where: { $0.id == anchor }) else { return false }
            position = p + 1
        }
        var card = file.cards[i]
        if from != kind { card.kind = kind; card.updatedAt = time }
        target.insert(card, at: position)
        for (n, moved) in target.enumerated() {
            guard let j = file.cards.firstIndex(where: { $0.id == moved.id }) else { continue }
            if moved.id == id { file.cards[j].kind = card.kind; file.cards[j].updatedAt = card.updatedAt }
            if file.cards[j].order != n { file.cards[j].order = n }
        }
        if from != kind {
            for (n, rest) in IdeasBoard.column(file, kind: from).enumerated() {
                if let j = file.cards.firstIndex(where: { $0.id == rest.id }), file.cards[j].order != n { file.cards[j].order = n }
            }
        }
        return file.cards != before
    }

    /// Tags the card with a sheet (or untags it).
    @discardableResult
    public static func toggleSheet(_ file: inout IdeasFile, id: String, sheet: String, at time: Double = now()) -> Bool {
        guard let i = file.cards.firstIndex(where: { $0.id == id }) else { return false }
        if let at = file.cards[i].sheets.firstIndex(of: sheet) {
            file.cards[i].sheets.remove(at: at)
        } else {
            guard file.cards[i].sheets.count < 50 else { return false }
            file.cards[i].sheets.append(sheet)
        }
        file.cards[i].updatedAt = time
        return true
    }

    /// The card's collection tag (nil = none).
    @discardableResult
    public static func setCollection(_ file: inout IdeasFile, id: String, collection: String?, at time: Double = now()) -> Bool {
        guard let i = file.cards.firstIndex(where: { $0.id == id }), file.cards[i].collection != collection else { return false }
        file.cards[i].collection = collection
        file.cards[i].updatedAt = time
        return true
    }

    /// Deletes the card (its sparring cache stays: a cache, and an undo brings the card back with it).
    @discardableResult
    public static func delete(_ file: inout IdeasFile, id: String) -> Bool {
        let before = file.cards.count
        file.cards.removeAll { $0.id == id }
        return file.cards.count != before
    }

    // MARK: → Bible note

    /// The name of the sheet a card becomes: its first line, white space collapsed, cut to the sheet name limit. Empty = the
    /// card has no text to make a note of.
    public static func noteName(of card: IdeaCard) -> String {
        let first = card.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return sanitizeBibleName(first)
    }

    /// "→ Bible note": a CONCEPT sheet named after the card's first line, the card's text in its main field (`definition`),
    /// and the card is REMOVED (one home: the text now lives in the sheet). A concept sheet of that name that exists already
    /// takes the text after its own (a name is never two sheets). Returns the sheet's id; false (nothing changed) when the
    /// card has no text or the bible is full.
    @discardableResult
    public static func makeBibleNote(
        _ ideas: inout IdeasFile, _ bible: inout BibleFile, card id: String, id sheetID: String = BibleEdits.newID(), at time: Double = now()
    ) -> String? {
        guard let card = ideas.cards.first(where: { $0.id == id }) else { return nil }
        let name = noteName(of: card)
        guard !name.isEmpty,
            let made = BibleEdits.add(&bible, kind: .concept, name: name, analysis: ScriptAnalysis(text: ""), id: sheetID, at: time),
            let i = bible.entries.firstIndex(where: { $0.id == made })
        else { return nil }
        let text = sanitizeBibleField(card.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let existing = bible.entries[i].fields["definition"] ?? ""
        bible.entries[i].fields["definition"] = existing.isEmpty ? text : sanitizeBibleField(existing + "\n\n" + text)
        bible.entries[i].updatedAt = time
        ideas.cards.removeAll { $0.id == id }
        return made
    }
}

// MARK: → Scene

/// What "→ Scene" does to the current script: ONE insertion.
public struct IdeaSceneStub: Equatable, Sendable {
    public var edit: TextEdit
    /// Where the caret goes: after `INT. ` of the new heading.
    public var caret: Int
}

public enum IdeaScene {
    /// After the scene that holds `caret` (a caret before the first heading, or a script without a scene: at the end of the
    /// text): a blank line, a heading stub `INT. ` and a synopsis line `= <first line of the card>`. Nil when the card has no
    /// text. `text` is the script as the editor holds it now (UTF-16 offsets).
    public static func stub(cardText: String, in text: String, caret: Int) -> IdeaSceneStub? {
        let first = cardText.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !first.isEmpty else { return nil }
        let ns = text as NSString
        let scenes = parseScreenplay(text).scenes
        var position = ns.length
        if let at = scenes.lastIndex(where: { $0.range.from <= caret }), caret >= scenes[0].range.from {
            position = min(max(scenes[at].range.to, scenes[at].range.from), ns.length)
        }
        // To the end of the line the scene ends on.
        if position > 0, position < ns.length, ns.character(at: position - 1) != 0x0A {
            let rest = ns.range(of: "\n", range: NSRange(location: position, length: ns.length - position))
            position = rest.location == NSNotFound ? ns.length : NSMaxRange(rest)
        }
        let nl = text.contains("\r\n") ? "\r\n" : "\n"
        // How many line ends there are before the insertion point (a blank line needs two).
        var ends = 0
        var back = position
        while back > 0, ends < 2 {
            let c = ns.character(at: back - 1)
            if c == 0x0A { ends += 1 } else if c != 0x0D { break }
            back -= 1
        }
        let lead = position == 0 ? "" : String(repeating: nl, count: 2 - ends)
        let after = position < ns.length && ns.character(at: position) != 0x0A && ns.character(at: position) != 0x0D ? nl : ""
        let head = "INT. "
        let insertion = lead + head + nl + "= " + first + nl + after
        return IdeaSceneStub(
            edit: TextEdit(range: position..<position, replacement: insertion), caret: position + (lead + head).utf16.count)
    }
}
