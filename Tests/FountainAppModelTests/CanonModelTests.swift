import FountainCore
import Foundation
import Testing

@testable import FountainAppModel

// Plan step 8: the pure part of the canon review. An accepted fact lives only in `canon.json`'s facts (I-P3): no edit here
// touches a sheet's text. Every decision is a function of the files, so the project session can make it one undo step.

@Suite struct CanonModelTests {
    static let source = SourceRef(script: "a.fountain", scene: "INT. SHOP - DAY", quote: "bends over a cracked set")

    static func bible() -> BibleFile {
        var jonas = OrderedMap<String>(); jonas["role"] = "Free text the author wrote."
        return BibleFile(entries: [
            BibleEntry(id: "b-jonas", kind: .character, name: "JONAS", aliases: ["Jo"], fields: jonas),
            BibleEntry(id: "b-shop", kind: .location, name: "RADIO SHOP"),
        ])
    }

    static func canon() -> CanonFile {
        CanonFile(
            facts: [CanonFact(id: "fact-old", sheet: "b-jonas", field: "background", text: "They meet at the crossing.", sources: [source], acceptedAt: 1)],
            proposals: CanonProposals(items: [
                CanonProposal(id: "p1", sheetName: "Jo", field: "role", text: "Repairs radios.", sources: [source]),
                CanonProposal(id: "p2", sheetName: "JONAS", field: "background", text: "Has known Mara for years.", sources: [source], conflictsWith: "fact-old"),
                CanonProposal(id: "p3", sheetName: "Nobody", field: "role", text: "Appears once.", sources: [source], conflictsWith: "fact-ghost"),
                CanonProposal(id: "p4", sheetName: "The Tide", field: "fact", text: "Rises at dawn.", sources: [source]),
            ], analyzedAt: 5))
    }

    @Test func rowsResolveTheSheetByNameOrAliasAndTheConflictOnlyWhenTheFactExists() {
        let rows = CanonReview.rows(canon: Self.canon(), bible: Self.bible())
        #expect(rows.map(\.id) == ["p1", "p2", "p3", "p4"])
        #expect(rows[0].sheet?.id == "b-jonas", "an alias resolves to its sheet")
        #expect(rows[1].isConflict && rows[1].existing?.id == "fact-old")
        #expect(!rows[2].isConflict && rows[2].sheet == nil, "an unknown conflictsWith id is a plain new proposal")
        #expect(rows[3].sheet == nil && rows[3].suggestedKind == nil, "`fact` belongs to every kind")
        #expect(rows[2].suggestedKind == .character, "`role` is a character field only")
        #expect(CanonReview.filtered(rows, .conflicts).map(\.id) == ["p2"])
        // By sheet: sorted by the sheet's name (JONAS, JONAS, Nobody, The Tide), stable inside a sheet.
        let shuffled = [rows[3], rows[1], rows[2], rows[0]]
        #expect(CanonReview.filtered(shuffled, .bySheet).map(\.id) == ["p2", "p1", "p3", "p4"])
    }

    @Test func suggestedKindIsTheOnlyKindThatHasTheField() {
        #expect(canonKind(forField: "voice") == .character)
        #expect(canonKind(forField: "atmosphere") == .location)
        #expect(canonKind(forField: "definition") == .concept)
        #expect(canonKind(forField: "history") == nil, "location and object both have it")
        #expect(canonKind(forField: "fact") == nil)
    }

    @Test func acceptAddsAFactAboutTheSheetKeepsTheVerifiedSourcesAndNeverTouchesTheSheet() throws {
        var canon = Self.canon()
        let bible = Self.bible()
        let before = bible.encoded()
        #expect(CanonEdits.accept(&canon, bible: bible, proposal: "p1", at: 99, factID: "fact-new"))
        let fact = try #require(canon.facts.last)
        #expect(fact == CanonFact(id: "fact-new", sheet: "b-jonas", field: "role", text: "Repairs radios.", sources: [Self.source], acceptedAt: 99))
        #expect(!canon.proposals.items.contains { $0.id == "p1" } && canon.proposals.items.count == 3)
        #expect(bible.encoded() == before, "I-P3: the sheet's text is untouched")
        // An edited statement is what is accepted; the sources stay.
        var edited = Self.canon()
        #expect(CanonEdits.accept(&edited, bible: bible, proposal: "p1", statement: "  Repairs old radios.  ", at: 1, factID: "f2"))
        #expect(edited.facts.last?.text == "Repairs old radios." && edited.facts.last?.sources == [Self.source])
        // A conflicting proposal is not accepted (that is Replace), neither is one without a sheet.
        #expect(!CanonEdits.accept(&canon, bible: bible, proposal: "p2"))
        #expect(!CanonEdits.accept(&canon, bible: bible, proposal: "p4"))
        #expect(!CanonEdits.accept(&canon, bible: bible, proposal: "missing"))
    }

    @Test func replaceRemovesTheOldFactAndAddsTheNewOne() throws {
        var canon = Self.canon()
        #expect(!CanonEdits.replace(&canon, bible: Self.bible(), proposal: "p1"), "no conflict, nothing to replace")
        #expect(CanonEdits.replace(&canon, bible: Self.bible(), proposal: "p2", at: 7, factID: "fact-2"))
        #expect(canon.facts.map(\.id) == ["fact-2"] && canon.facts[0].text == "Has known Mara for years.")
        #expect(!canon.proposals.items.contains { $0.id == "p2" })
    }

    @Test func createSheetAndAcceptMakesTheSheetAndTheFactTogether() throws {
        var canon = Self.canon()
        var bible = Self.bible()
        #expect(!CanonEdits.acceptCreatingSheet(&canon, &bible, proposal: "p1", kind: .character), "p1 has a sheet")
        #expect(CanonEdits.acceptCreatingSheet(&canon, &bible, proposal: "p4", kind: .concept, at: 3, sheetID: "b-tide", factID: "fact-tide"))
        let sheet = try #require(bible.entries.first { $0.id == "b-tide" })
        #expect(sheet.name == "The Tide" && sheet.kind == .concept && sheet.fields.entries.isEmpty, "a new, empty sheet: the fact is not written into it")
        #expect(canon.facts.last == CanonFact(id: "fact-tide", sheet: "b-tide", field: "fact", text: "Rises at dawn.", sources: [Self.source], acceptedAt: 3))
        #expect(!canon.proposals.items.contains { $0.id == "p4" })
    }

    @Test func rejectRemembersTheKeyOnceAndTheKeyIsTheOneAcceptedFactsUse() throws {
        var canon = Self.canon()
        let bible = Self.bible()
        let key = CanonKey.key(of: canon.proposals.items[0], in: bible)
        #expect(CanonEdits.reject(&canon, bible: bible, proposal: "p1"))
        #expect(canon.proposals.rejected == [key] && canon.proposals.items.count == 3)
        #expect(key == CanonKey.key(sheetName: "JONAS", field: "role", statement: "repairs radios"))
        #expect(!CanonEdits.reject(&canon, bible: bible, proposal: "p1"))
        // An accepted fact has the same key as the proposal it came from.
        var accepted = Self.canon()
        CanonEdits.accept(&accepted, bible: bible, proposal: "p1", factID: "f")
        #expect(CanonKey.key(of: accepted.facts.last!, in: bible) == key)
        // A run that finishes later does not bring either back.
        let again = CanonProposal(id: "p9", sheetName: "Jo", field: "role", text: "Repairs radios!", sources: [])
        #expect(CanonEdits.fresh([again], canon: canon, bible: bible).isEmpty)
        #expect(CanonEdits.fresh([again], canon: accepted, bible: bible).isEmpty)
        #expect(CanonEdits.fresh([again], canon: Self.canon(), bible: bible).count == 1)
    }

    @Test func removeFactAndTheFieldGroupsOfASheet() throws {
        var canon = Self.canon()
        let bible = Self.bible()
        CanonEdits.accept(&canon, bible: bible, proposal: "p1", at: 2, factID: "f-role")
        let jonas = bible.entries[0]
        let groups = CanonReview.groups(of: jonas, canon: canon)
        #expect(groups.map(\.field) == ["role", "background"], "the kind's fields in their order")
        #expect(groups[0].facts.map(\.id) == ["f-role"])
        #expect(CanonReview.groups(of: bible.entries[1], canon: canon).isEmpty)
        #expect(CanonEdits.removeFact(&canon, id: "fact-old") && !CanonEdits.removeFact(&canon, id: "fact-old"))
        #expect(CanonReview.groups(of: jonas, canon: canon).map(\.field) == ["role"])
    }

    @Test func theCanonFileRoundTripsWithProposalsAndRejectedKeys() throws {
        var canon = Self.canon()
        CanonEdits.reject(&canon, bible: Self.bible(), proposal: "p1")
        let text = canon.encoded()
        #expect(try CanonFile(decoding: text) == canon)
        #expect(canon.proposals.rejected.allSatisfy { $0.count == 64 })
    }
}
