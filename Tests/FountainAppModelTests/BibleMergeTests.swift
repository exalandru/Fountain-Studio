import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

/// Plan step 3b: the pure bible merge (Q3). Every rule of the brief has a row here.
@Suite struct BibleMergeTests {
    typealias Decisions = [BibleConflict.ID: BibleMergeDecision]

    static func sheet(
        _ id: String, _ name: String, kind: BibleEntryKind = .character, aliases: [String] = [], image: String? = nil,
        fields: [String: String] = [:], relations: [String] = [], at time: Double = 1
    ) -> BibleEntry {
        var map = OrderedMap<String>()
        for key in kind.fields { if let text = fields[key] { map[key] = text } }
        return BibleEntry(
            id: id, kind: kind, name: name, aliases: aliases, image: image, fields: map, updatedAt: time,
            relations: relations.map { BibleRelation(target: $0, text: "knows") })
    }

    static func incoming(_ script: String, _ entries: [BibleEntry], images: [String: String] = [:]) -> BibleIncoming {
        BibleIncoming(scriptPath: "S/\(script).fountain", scriptName: script, bible: BibleFile(entries: entries), imageFingerprints: images)
    }

    static func merged(_ plan: BibleMergePlan, _ decisions: Decisions = [:]) throws -> BibleMerged {
        switch plan.apply(decisions) {
        case .success(let merged): return merged
        case .failure(let error): throw error
        }
    }

    static func entry(_ file: BibleFile, _ name: String) -> BibleEntry? { file.entries.first { $0.name == name } }

    @Test func chosenReadingVoicesFollowTheSheet() throws {
        var a = Self.sheet("bib-m", "MARA")
        a.readingVoices["mistral"] = "left"
        var b = Self.sheet("bib-x", "MARA")
        b.readingVoices["mistral"] = "right"
        b.readingVoices["google"] = "Kore"
        let plan = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Ep1", [b])])
        let voices = try Self.merged(plan).bible.entries[0].readingVoices
        #expect(voices["mistral"] == "left" && voices["google"] == "Kore")
    }

    // MARK: Identical, fill, conflict

    @Test func identicalSheetsAndFieldsMergeSilently() throws {
        let a = Self.sheet("bib-m", "MARA", fields: ["role": "Lead", "voice": "Clipped."])
        let b = Self.sheet("bib-x", "mara", fields: ["role": "Lead", "voice": "Clipped."])
        let plan = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Ep1", [b])])
        #expect(plan.counts.identicalSheets == 1 && plan.counts.identicalFields == 2)
        #expect(plan.counts.conflicts == 0 && plan.counts.newSheets == 0 && plan.counts.resultSheets == 1)
        #expect(plan.conflicts.isEmpty && plan.aliasMatches.isEmpty)
        let out = try Self.merged(plan)
        #expect(out.bible.entries == [a], "the base sheet, unchanged")
    }

    @Test func oneEmptySideIsFilledSilently() throws {
        let a = Self.sheet("bib-m", "MARA", fields: ["role": "Lead"])
        let b = Self.sheet("bib-x", "MARA", fields: ["wants": "Quiet."])
        let plan = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Ep1", [b])])
        // role: the incoming side is empty (nothing to bring, not counted); wants: the base side is empty: filled.
        #expect(plan.counts.filledFields == 1 && plan.counts.conflicts == 0 && plan.counts.identicalSheets == 0)
        let mara = try #require(Self.entry(try Self.merged(plan).bible, "MARA"))
        #expect(mara.fields["role"] == "Lead" && mara.fields["wants"] == "Quiet.")
        #expect(mara.id == "bib-m", "the base id is kept")
    }

    @Test func aDifferingFieldIsOneConflictWithBothValuesAndScripts() throws {
        let a = Self.sheet("bib-m", "MARA", fields: ["voice": "Clipped.", "role": "Lead"])
        let b = Self.sheet("bib-x", "MARA", fields: ["voice": "Chatty.", "role": "Lead"])
        let plan = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Static — Ep. 1", [b])])
        #expect(plan.conflicts.count == 1)
        let c = try #require(plan.conflicts.first)
        #expect(c.sheetName == "MARA" && c.field == "voice" && c.kind == .character)
        #expect(c.left == "Clipped." && c.leftScript == nil && c.right == "Chatty." && c.rightScript == "Static — Ep. 1")
        #expect(c.allowsBoth && c.id == .init(sheet: "bib-m", field: "voice", source: 0))
        #expect(plan.counts.conflicts == 1 && plan.counts.identicalFields == 1)
        #expect(try Self.entry(Self.merged(plan, [c.id: .keepLeft]).bible, "MARA")?.fields["voice"] == "Clipped.")
        #expect(try Self.entry(Self.merged(plan, [c.id: .keepRight]).bible, "MARA")?.fields["voice"] == "Chatty.")
    }

    @Test func applyRefusesWithAnUndecidedConflict() {
        let a = Self.sheet("bib-m", "MARA", fields: ["voice": "Clipped."])
        let b = Self.sheet("bib-x", "MARA", fields: ["voice": "Chatty."])
        let plan = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Ep1", [b])])
        let id = plan.conflicts[0].id
        #expect(plan.apply([:]) == .failure(.undecided([id])))
        #expect(plan.undecided([:]).count == 1 && plan.undecided([id: .keepLeft]).isEmpty)
        // A decision of no conflict changes nothing; a decided plan applies.
        let stray = BibleConflict.ID(sheet: "nope", field: "role", source: 0)
        if case .failure = plan.apply([id: .keepLeft, stray: .keepRight]) { Issue.record("a stray decision made apply fail") }
    }

    @Test func keepBothIsLeftThenFromScriptThenRightExactly() throws {
        let left = "Clipped. Counts out loud when she is nervous."
        let right = "Chatty to camera, clipped off it."
        let plan = BibleMerge.plan(
            base: BibleFile(entries: [Self.sheet("bib-m", "MARA", fields: ["voice": left])]),
            incoming: [Self.incoming("Static — Ep. 1", [Self.sheet("bib-x", "MARA", fields: ["voice": right])])])
        let id = plan.conflicts[0].id
        let both = try Self.entry(Self.merged(plan, [id: .keepBoth]).bible, "MARA")?.fields["voice"]
        #expect(both == left + "\n\n" + "From Static — Ep. 1: " + right)
        #expect(plan.preview(of: plan.conflicts[0], .keepBoth, decisions: [:]) == both)
    }

    @Test func keepBothIsCutAtTheFieldLimitNeverRefused() throws {
        let left = String(repeating: "a", count: 3_980)
        let right = String(repeating: "b", count: 200)
        let plan = BibleMerge.plan(
            base: BibleFile(entries: [Self.sheet("bib-m", "MARA", fields: ["voice": left])]),
            incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "MARA", fields: ["voice": right])])])
        let value = try #require(Self.entry(Self.merged(plan, [plan.conflicts[0].id: .keepBoth]).bible, "MARA")?.fields["voice"])
        #expect(value.utf16.count == maxBibleFieldLength)
        #expect(value.hasPrefix(left + "\n\nFrom Ep1: "))
        // And the file round-trips: nothing was left that the reader would cut again.
        let file = try BibleFile(decoding: BibleFile(entries: [Self.entry(Self.merged(plan, [plan.conflicts[0].id: .keepBoth]).bible, "MARA")!]).encoded())
        #expect(file.entries[0].fields["voice"] == value)
    }

    @Test func whitespaceDifferencesAreNotConflicts() {
        let a = Self.sheet("bib-m", "MARA", fields: ["voice": "Clipped.  Counts\tout loud.\n"])
        let b = Self.sheet("bib-x", "MARA", fields: ["voice": " Clipped. Counts out loud."])
        let plan = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Ep1", [b])])
        #expect(plan.conflicts.isEmpty && plan.counts.identicalFields == 1)
        #expect(BibleMerge.normalised("a \n\n b") == "a\n\nb")
    }

    @Test func aDifferentTextThatIsASubstringOfTheLeftOneIsStillAConflict() throws {
        // No "text inside text" rule: equality is the sanitiser's normalised equality only.
        let a = Self.sheet("bib-m", "MARA", fields: ["voice": "Clipped.\n\nFrom Ep1: Chatty."])
        let b = Self.sheet("bib-x", "MARA", fields: ["voice": "Chatty."])
        let plan = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Ep1", [b])])
        #expect(plan.conflicts.count == 1 && plan.counts.identicalFields == 0)
        #expect(plan.conflicts[0].left == "Clipped.\n\nFrom Ep1: Chatty." && plan.conflicts[0].right == "Chatty.")
        // The same text (after whitespace normalisation) is equal: no conflict.
        let same = Self.sheet("bib-y", "MARA", fields: ["voice": " Clipped.  \n\nFrom Ep1:\tChatty. "])
        let equal = BibleMerge.plan(base: BibleFile(entries: [a]), incoming: [Self.incoming("Ep1", [same])])
        #expect(equal.conflicts.isEmpty && equal.counts.identicalFields == 1)
    }

    @Test func theBasesMigrationRecordsSurviveApply() throws {
        let record = BibleMigrationRecord(script: "Ep0.fountain", sha256: String(repeating: "ab", count: 32))
        let base = BibleFile(entries: [Self.sheet("bib-m", "MARA")], migrated: [record])
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "ZOE")])])
        #expect(try Self.merged(plan).bible.migrated == [record])
    }

    // MARK: Matching

    @Test func sheetsMatchOnKindAndFoldedNameOrAlias() throws {
        let base = BibleFile(entries: [
            Self.sheet("bib-1", "ÉLOÏSE"), Self.sheet("bib-2", "CAFE", kind: .location),
            Self.sheet("bib-3", "MARA", aliases: ["La Fille"]),
        ])
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [
            Self.sheet("bib-a", "eloise"),                      // folded name: same sheet
            Self.sheet("bib-b", "CAFE"),                        // same name, another kind: a new sheet
            Self.sheet("bib-c", "Mara"),                        // name
            Self.sheet("bib-d", "ZOE", aliases: ["la fille"]),  // an alias both cover: an alias match
        ])])
        #expect(plan.counts.newSheets == 1 && plan.counts.aliasMatches == 1)
        #expect(plan.counts.resultSheets == 4, "É, CAFE (location), MARA and the CAFE character")
        let match = try #require(plan.aliasMatches.first)
        #expect(match.incomingName == "ZOE" && match.resultName == "MARA" && foldedEquals(match.sharedName, "la fille"))
        let out = try Self.merged(plan).bible
        #expect(Self.entry(out, "MARA")?.aliases.contains("ZOE") == true, "the incoming name becomes an alias of the sheet")
    }

    @Test func aNameMatchBeatsAnAliasMatch() {
        let base = BibleFile(entries: [Self.sheet("bib-1", "MARA", aliases: ["JONAS"]), Self.sheet("bib-2", "JONAS")])
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "JONAS", fields: ["role": "Friend"])])])
        #expect(plan.counts.aliasMatches == 0, "it merged by name into JONAS, not by alias into MARA")
        #expect(plan.counts.resultSheets == 2)
    }

    @Test func anAliasMatchCanBeKeptSeparate() throws {
        let base = BibleFile(entries: [Self.sheet("bib-m", "MARA", aliases: ["LA FILLE"], fields: ["role": "Lead"])])
        let source = Self.incoming("Static — Ep. 1", [Self.sheet("bib-f", "LA FILLE", fields: ["role": "Mysterious"])])
        let merged = BibleMerge.plan(base: base, incoming: [source])
        let match = try #require(merged.aliasMatches.first)
        #expect(!match.isSeparate && merged.counts.resultSheets == 1 && merged.conflicts.count == 1, "merged: the role differs")

        let apart = BibleMerge.plan(base: base, incoming: [source], separate: [match.id])
        #expect(apart.aliasMatches.first?.isSeparate == true && apart.aliasMatches.first?.id == match.id)
        #expect(apart.counts.resultSheets == 2 && apart.conflicts.isEmpty, "separate: its own sheet, nothing to decide")
        let out = try Self.merged(apart).bible
        #expect(out.entries.map(\.name) == ["MARA", "LA FILLE"])
        #expect(Self.entry(out, "LA FILLE")?.fields["role"] == "Mysterious")
        #expect(Self.entry(out, "MARA")?.fields["role"] == "Lead")
    }

    @Test func twoSheetsOfOneIncomingBibleStayTwoSheets() {
        let plan = BibleMerge.plan(base: BibleFile(), incoming: [
            Self.incoming("Ep1", [Self.sheet("bib-1", "MARA", aliases: ["LA FILLE"]), Self.sheet("bib-2", "LA FILLE")]),
        ])
        #expect(plan.counts.resultSheets == 2 && plan.counts.newSheets == 2 && plan.aliasMatches.isEmpty)
    }

    // MARK: Pictures

    @Test func aPictureOnlyOneSideHasIsCopiedUnderTheSheetsId() throws {
        let plan = BibleMerge.plan(
            base: BibleFile(entries: [Self.sheet("bib-m", "MARA")]),
            incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "MARA", image: "bib-x.heic")], images: ["bib-x.heic": "F1"])])
        #expect(plan.counts.filledFields == 1 && plan.conflicts.isEmpty)
        #expect(plan.copies == [BiblePortraitCopy(fromScript: "S/Ep1.fountain", fromName: "bib-x.heic", toName: "bib-m.heic")])
        let out = try Self.merged(plan)
        let mara = try #require(Self.entry(out.bible, "MARA"))
        #expect(mara.image == "bib-m.heic" && isBibleImageName("bib-m.heic", id: mara.id))
        #expect(out.copies == plan.copies && out.removals.isEmpty)
    }

    @Test func twoDifferentPicturesAreAConflictWithoutKeepBoth() throws {
        let base = BibleFile(entries: [Self.sheet("bib-m", "MARA", image: "bib-m.png")])
        let plan = BibleMerge.plan(
            base: base, baseImageFingerprints: ["bib-m.png": "F0"],
            incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "MARA", image: "bib-x.heic")], images: ["bib-x.heic": "F1"])])
        let c = try #require(plan.conflicts.first)
        #expect(c.field == BibleMerge.imageField && !c.allowsBoth && plan.conflicts.count == 1)
        #expect(plan.apply([c.id: .keepBoth]) == .failure(.invalidDecision(c.id)), "no keep both for a picture")
        let left = try Self.merged(plan, [c.id: .keepLeft])
        #expect(Self.entry(left.bible, "MARA")?.image == "bib-m.png" && left.copies.isEmpty && left.removals.isEmpty)
        let right = try Self.merged(plan, [c.id: .keepRight])
        #expect(Self.entry(right.bible, "MARA")?.image == "bib-m.heic")
        #expect(right.copies == [BiblePortraitCopy(fromScript: "S/Ep1.fountain", fromName: "bib-x.heic", toName: "bib-m.heic")])
        #expect(right.removals == ["bib-m.png"], "the base's old picture goes once nothing names it")
    }

    @Test func theSamePictureTwiceIsIdenticalAndAnUnreadableOneCountsAsNone() throws {
        let base = BibleFile(entries: [Self.sheet("bib-m", "MARA", image: "bib-m.png")])
        let same = BibleMerge.plan(
            base: base, baseImageFingerprints: ["bib-m.png": "F0"],
            incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "MARA", image: "bib-x.png")], images: ["bib-x.png": "F0"])])
        #expect(same.conflicts.isEmpty && same.counts.identicalFields == 1 && same.copies.isEmpty)
        // The incoming picture is not on disk (a previous run moved it): no picture, no conflict, the base keeps its own.
        let gone = BibleMerge.plan(
            base: base, baseImageFingerprints: ["bib-m.png": "F0"],
            incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "MARA", image: "bib-x.png")], images: [:])])
        #expect(gone.conflicts.isEmpty && gone.copies.isEmpty)
        #expect(try Self.entry(Self.merged(gone).bible, "MARA")?.image == "bib-m.png")
    }

    // MARK: Ids and relations

    @Test func aCollidingIdGetsAFreshOneAndRelationsFollowIt() throws {
        let base = BibleFile(entries: [Self.sheet("bib-1", "ALICE")])
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [
            Self.sheet("bib-1", "BOB"),                              // same id, another sheet
            Self.sheet("bib-2", "CAROL", relations: ["bib-1"]),      // knows BOB (in the incoming bible's ids)
        ])])
        let out = try Self.merged(plan).bible
        let bob = try #require(Self.entry(out, "BOB"))
        #expect(bob.id != "bib-1" && isBibleId(bob.id), "a fresh valid id: \(bob.id)")
        #expect(Self.entry(out, "ALICE")?.id == "bib-1")
        #expect(Set(out.entries.map(\.id)).count == 3, "ids are unique")
        #expect(Self.entry(out, "CAROL")?.relations.map(\.target) == [bob.id], "the relation follows the remap")
        // Nothing but relations follow: the plan is deterministic, so a recomputed plan names the sheet the same way.
        let again = try Self.merged(BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [Self.sheet("bib-1", "BOB")])])).bible
        #expect(Self.entry(again, "BOB")?.id == bob.id)
    }

    @Test func aRelationToAMatchedSheetPointsAtTheBaseSheetAndRelationsAreUnitedByTarget() throws {
        let base = BibleFile(entries: [
            Self.sheet("bib-1", "ALICE", relations: ["bib-3"]), Self.sheet("bib-3", "DAVE"),
        ])
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [
            Self.sheet("bib-9", "ALICE", relations: ["bib-3", "bib-7"]),   // already there / new
            Self.sheet("bib-7", "ERIN", relations: ["bib-9"]),              // ALICE, under the incoming id
        ])])
        let out = try Self.merged(plan).bible
        #expect(Self.entry(out, "ALICE")?.relations.map(\.target) == ["bib-3", "bib-7"], "union by target, no duplicate")
        #expect(Self.entry(out, "ERIN")?.relations.map(\.target) == ["bib-1"], "bib-9 is ALICE: bib-1 in the result")
    }

    @Test func aPictureOfARemappedSheetKeepsANameThatMatchesItsNewId() throws {
        let base = BibleFile(entries: [Self.sheet("bib-1", "ALICE", image: "bib-1.png")])
        let plan = BibleMerge.plan(
            base: base, baseImageFingerprints: ["bib-1.png": "F0"],
            incoming: [Self.incoming("Ep1", [Self.sheet("bib-1", "BOB", image: "bib-1.png")], images: ["bib-1.png": "F1"])])
        let out = try Self.merged(plan)
        let bob = try #require(Self.entry(out.bible, "BOB"))
        #expect(bob.image == bibleImageName(id: bob.id, ext: "png") && bob.image != "bib-1.png")
        #expect(Self.entry(out.bible, "ALICE")?.image == "bib-1.png")
        #expect(out.copies == [BiblePortraitCopy(fromScript: "S/Ep1.fountain", fromName: "bib-1.png", toName: bob.image!)])
        #expect(plan.copies == out.copies, "the plan already lists every copy")
        #expect(isBibleImageName(bob.image!, id: bob.id))
    }

    // MARK: Counts, idempotence, several incoming bibles

    @Test func theCountsOfASheetAddUpTable() throws {
        let base = BibleFile(entries: [
            Self.sheet("bib-1", "MARA", aliases: ["LA FILLE"], fields: ["role": "Lead", "voice": "Clipped.", "fears": "Dark"]),
            Self.sheet("bib-2", "SHOP", kind: .location, fields: ["atmosphere": "Cold."]),
            Self.sheet("bib-3", "RADIO", kind: .object, fields: ["significance": "Old."]),
        ])
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [
            Self.sheet("bib-a", "MARA", fields: ["role": "Lead", "voice": "Chatty.", "arc": "Grows"]),  // role identical, voice conflict, arc filled (fears: nothing to bring)
            Self.sheet("bib-b", "SHOP", kind: .location, fields: ["atmosphere": "Cold."]),                // identical sheet, 1 identical field
            Self.sheet("bib-c", "DAVE", fields: ["role": "x"]),                                           // new
            Self.sheet("bib-d", "LA FILLE", fields: ["role": "Lead"]),                                    // alias match
        ])])
        #expect(plan.counts == BibleMergeCounts(
            identicalSheets: 2, identicalFields: 3, filledFields: 1, aliasMatches: 1, conflicts: 1, newSheets: 1, resultSheets: 4))
    }

    @Test func mergingABibleIntoAProjectThatAlreadyHoldsItIsANoOp() throws {
        let a = [
            Self.sheet("bib-1", "ALICE", fields: ["role": "Lead"], relations: ["bib-2"]),
            Self.sheet("bib-2", "BOB", image: "bib-2.png", fields: ["role": "Friend"]),
        ]
        let first = Self.incoming("Ep1", a, images: ["bib-2.png": "F2"])
        let second = Self.incoming("Ep2", [
            Self.sheet("bib-1", "CAROL", fields: ["role": "Boss"]),                      // id collides with ALICE
            Self.sheet("bib-5", "ALICE", fields: ["role": "Lead", "wants": "Peace"], relations: ["bib-1"]),
        ])
        let plan = BibleMerge.plan(base: BibleFile(), incoming: [first, second])
        let project = try Self.merged(plan).bible
        #expect(project.entries.count == 3)
        // The project's pictures are named after the project's ids; their bytes are the same as the companion's.
        var fingerprints: [String: String] = [:]
        for e in project.entries { if let image = e.image { fingerprints[image] = "F2" } }
        for incomingBible in [first, second] {
            let again = BibleMerge.plan(base: project, baseImageFingerprints: fingerprints, incoming: [incomingBible])
            let label: String = incomingBible.scriptName
            #expect(again.conflicts.isEmpty, Comment(rawValue: "no conflict re-merging " + label))
            #expect(again.counts.newSheets == 0 && again.counts.resultSheets == project.entries.count)
            #expect(again.copies.isEmpty)
            #expect(try Self.merged(again).bible == project, "the bible is unchanged")
        }
    }

    @Test func threeBiblesDisagreeingOnOneFieldChainTheDecisions() throws {
        func bible(_ text: String) -> BibleIncoming { Self.incoming(text, [Self.sheet("bib-\(text)", "MARA", fields: ["voice": text])]) }
        let plan = BibleMerge.plan(base: BibleFile(), incoming: [bible("A"), bible("B"), bible("B"), bible("C")])
        // A is the first holder; B differs (a conflict); the second B is the same as the first: nothing; C differs: a conflict.
        #expect(plan.conflicts.map(\.rightScript) == ["B", "C"] && plan.conflicts.map(\.left) == ["A", "A"])
        #expect(plan.conflicts.map(\.leftScript) == ["A", "A"], "a sheet an incoming bible added: its script is the left side")
        let (cb, cc) = (plan.conflicts[0], plan.conflicts[1])
        #expect(plan.apply([cb.id: .keepRight]) == .failure(.undecided([cc.id])))
        // After "keep right" on the first, the left of the second is B.
        #expect(plan.effectiveLeft(of: cc, decisions: [cb.id: .keepRight]) == "B")
        #expect(plan.effectiveLeft(of: cc, decisions: [cb.id: .keepLeft]) == "A")
        let both = try Self.merged(plan, [cb.id: .keepRight, cc.id: .keepBoth])
        #expect(Self.entry(both.bible, "MARA")?.fields["voice"] == "B\n\nFrom C: C")
        #expect(try Self.entry(Self.merged(plan, [cb.id: .keepLeft, cc.id: .keepRight]).bible, "MARA")?.fields["voice"] == "C")
    }

    @Test func aResultOverTheLimitIsRefused() {
        let base = BibleFile(entries: (0..<maxBibleEntries).map { Self.sheet("bib-\($0)", "N\($0)") })
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [Self.sheet("bib-new", "EXTRA")])])
        #expect(plan.overLimit && plan.counts.resultSheets == maxBibleEntries + 1)
        #expect(plan.apply([:]) == .failure(.overLimit))
    }

    @Test func theBaseOrderRootFieldsAndTimestampsAreKept() throws {
        var base = BibleFile(entries: [Self.sheet("bib-1", "ZED", at: 5), Self.sheet("bib-2", "ABE", at: 5)])
        base.extra["note"] = .string("kept")
        let plan = BibleMerge.plan(base: base, incoming: [Self.incoming("Ep1", [Self.sheet("bib-x", "ABE", fields: ["role": "r"], at: 9)])])
        let out = try Self.merged(plan).bible
        #expect(out.entries.map(\.name) == ["ZED", "ABE"] && out.extra["note"] != nil)
        #expect(Self.entry(out, "ABE")?.updatedAt == 9)
    }
}
