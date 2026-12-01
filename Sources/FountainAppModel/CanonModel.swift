import FountainCore
import Foundation

// Canon review (plan step 8). PURE: the proposals of `canon.json`, the sheets of the bible and the facts accepted go in; rows
// and edits come out. An accepted fact lives ONLY in `canon.json` `facts` (I-P3): no function here writes a sheet's text. Every
// edit is a function of the files, so that the project session can make it ONE undo step.

/// One proposal as the review list shows it.
public struct CanonRow: Identifiable, Equatable, Sendable {
    public var proposal: CanonProposal
    /// The sheet the proposal names; nil = nobody in the bible has that name (Accept becomes "Create … sheet and accept").
    public var sheet: BibleEntry?
    /// The accepted fact the proposal contradicts, when `conflictsWith` names one that exists (Accept becomes Replace).
    public var existing: CanonFact?
    public var id: String { proposal.id }
    public var isConflict: Bool { existing != nil }
    /// The kind a new sheet is offered with (the only kind that has the field), nil when several have it.
    public var suggestedKind: BibleEntryKind? { canonKind(forField: proposal.field) }
}

/// The accepted facts of one sheet that share a field (the inspector's Canon section groups by the field's label).
public struct CanonFieldGroup: Equatable, Sendable, Identifiable {
    public var field: String
    public var facts: [CanonFact]
    public var id: String { field }
}

public enum CanonReview {
    /// The pending proposals as rows, in the cache's order. An unknown `conflictsWith` id is a plain new proposal.
    public static func rows(canon: CanonFile, bible: BibleFile) -> [CanonRow] {
        canon.proposals.items.map { item in
            CanonRow(
                proposal: item, sheet: resolveCanonSheet(named: item.sheetName, field: item.field, in: bible),
                existing: item.conflictsWith.flatMap { id in canon.facts.first { $0.id == id } })
        }
    }

    /// "Conflicts" keeps the conflicting rows; "By sheet" sorts by the sheet's name (stable); "All" is the cache's order.
    public enum Filter: String, CaseIterable, Sendable { case all, conflicts, bySheet }

    public static func filtered(_ rows: [CanonRow], _ filter: Filter) -> [CanonRow] {
        switch filter {
        case .all: return rows
        case .conflicts: return rows.filter(\.isConflict)
        case .bySheet:
            return rows.enumerated().sorted { a, b in
                let x = CanonKey.fold(a.element.sheet?.name ?? a.element.proposal.sheetName)
                let y = CanonKey.fold(b.element.sheet?.name ?? b.element.proposal.sheetName)
                return x != y ? x < y : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// The rows whose statement or sheet name contains `query` (case, accents and spacing folded). An empty query keeps every row.
    public static func searched(_ rows: [CanonRow], _ query: String) -> [CanonRow] {
        let needle = CanonKey.fold(query)
        guard !needle.isEmpty else { return rows }
        return rows.filter { row in
            [row.proposal.text, row.proposal.sheetName, row.sheet?.name ?? ""].contains { CanonKey.fold($0).contains(needle) }
        }
    }

    /// The accepted facts of a sheet grouped by field: the kind's fields in their order, `fact`, then any other key in the
    /// order it was first accepted.
    public static func groups(of entry: BibleEntry, canon: CanonFile) -> [CanonFieldGroup] {
        let mine = canon.facts.filter { $0.sheet == entry.id }
        var order = entry.kind.fields + ["fact"]
        for fact in mine where !order.contains(fact.field) { order.append(fact.field) }
        return order.compactMap { field in
            let facts = mine.filter { $0.field == field }
            return facts.isEmpty ? nil : CanonFieldGroup(field: field, facts: facts)
        }
    }
}

public enum CanonEdits {
    public static func newFactID() -> String { "fact-" + UUID().uuidString.lowercased() }
    public static func now() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

    /// The proposals of a finished run, minus what was accepted or rejected while it ran (the same key as the extraction).
    public static func fresh(_ proposals: [CanonProposal], canon: CanonFile, bible: BibleFile) -> [CanonProposal] {
        var seen = Set(canon.proposals.rejected)
        for fact in canon.facts { if let key = CanonKey.key(of: fact, in: bible) { seen.insert(key) } }
        return proposals.filter { seen.insert(CanonKey.key(of: $0, in: bible)).inserted }
    }

    /// Accept: the proposal becomes a fact about its sheet (the statement may have been edited; its sources are the verified
    /// ones) and leaves the list. The sheet must exist and the proposal must not conflict (that is `replace`).
    @discardableResult
    public static func accept(
        _ canon: inout CanonFile, bible: BibleFile, proposal id: String, statement: String? = nil, at time: Double = now(),
        factID: String = newFactID()
    ) -> Bool {
        guard let row = CanonReview.rows(canon: canon, bible: bible).first(where: { $0.id == id }), let sheet = row.sheet, !row.isConflict
        else { return false }
        return add(&canon, row.proposal, sheet: sheet, statement: statement, removing: nil, at: time, factID: factID)
    }

    /// Replace: the accepted fact the proposal contradicts is removed and the proposal is accepted in its place.
    @discardableResult
    public static func replace(
        _ canon: inout CanonFile, bible: BibleFile, proposal id: String, statement: String? = nil, at time: Double = now(),
        factID: String = newFactID()
    ) -> Bool {
        guard let row = CanonReview.rows(canon: canon, bible: bible).first(where: { $0.id == id }), let sheet = row.sheet,
            let old = row.existing
        else { return false }
        return add(&canon, row.proposal, sheet: sheet, statement: statement, removing: old.id, at: time, factID: factID)
    }

    /// "Create <kind> sheet and accept": the sheet is made (named as the proposal names it) and the fact is accepted about it.
    /// False when the proposal's sheet exists already (use `accept`) or the bible is full.
    @discardableResult
    public static func acceptCreatingSheet(
        _ canon: inout CanonFile, _ bible: inout BibleFile, proposal id: String, kind: BibleEntryKind, statement: String? = nil,
        at time: Double = now(), sheetID: String = BibleEdits.newID(), factID: String = newFactID()
    ) -> Bool {
        guard let row = CanonReview.rows(canon: canon, bible: bible).first(where: { $0.id == id }), row.sheet == nil,
            BibleEdits.add(&bible, kind: kind, name: row.proposal.sheetName, analysis: ScriptAnalysis(text: ""), id: sheetID, at: time) == sheetID,
            let sheet = bible.entries.first(where: { $0.id == sheetID })
        else { return false }
        return add(&canon, row.proposal, sheet: sheet, statement: statement, removing: row.existing?.id, at: time, factID: factID)
    }

    private static func add(
        _ canon: inout CanonFile, _ proposal: CanonProposal, sheet: BibleEntry, statement: String?, removing old: String?,
        at time: Double, factID: String
    ) -> Bool {
        let edited = statement?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = limit(edited.isEmpty ? proposal.text : edited, 4_000)
        if old == nil && canon.facts.count >= 5_000 { return false }
        if let old { canon.facts.removeAll { $0.id == old } }
        canon.proposals.items.removeAll { $0.id == proposal.id }
        canon.facts.append(CanonFact(id: factID, sheet: sheet.id, field: proposal.field, text: text, sources: proposal.sources, acceptedAt: time))
        return true
    }

    /// Reject: the proposal leaves the list and its key is remembered (`proposals.rejected`), so a re-run does not propose it.
    @discardableResult
    public static func reject(_ canon: inout CanonFile, bible: BibleFile, proposal id: String) -> Bool {
        guard let item = canon.proposals.items.first(where: { $0.id == id }) else { return false }
        let key = CanonKey.key(of: item, in: bible)
        canon.proposals.items.removeAll { $0.id == id }
        if !canon.proposals.rejected.contains(key) {
            canon.proposals.rejected.append(key)
            if canon.proposals.rejected.count > 5_000 { canon.proposals.rejected.removeFirst(canon.proposals.rejected.count - 5_000) }
        }
        return true
    }

    /// Removes an accepted fact (the sheet's Canon section).
    @discardableResult
    public static func removeFact(_ canon: inout CanonFile, id: String) -> Bool {
        let before = canon.facts.count
        canon.facts.removeAll { $0.id == id }
        return canon.facts.count != before
    }

    private static func limit(_ text: String, _ count: Int) -> String {
        text.utf16.count <= count ? text : String(decoding: Array(text.utf16.prefix(count)), as: UTF16.self)
    }
}
