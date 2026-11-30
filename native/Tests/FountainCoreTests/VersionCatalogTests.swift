import Foundation
import Testing
@testable import FountainCore

/// The pure rules of the versions catalog: take / rename / delete plans, the limit, the comparison with now and the
/// two restores (one text edit each).
@Suite struct VersionCatalogTests {
    static let naming = VersionNaming(timeZone: TimeZone(identifier: "Europe/Paris")!)
    static let v1 = """
        Title: Le Phare

        INT. HALL - JOUR

        Julie attend.

        JULIE
        On y va ?

        EXT. RUE - NUIT

        Il pleut.

        INT. CAVE - NUIT

        Rien ne bouge.
        """ + "\n"

    // MARK: Plans

    @Test func takeAddsTheNewestVersionFirstWithMeasuredStats() throws {
        let planned = try planTakeVersion(VersionsIndex(), name: "  Avant   l’acte III ", text: Self.v1, id: "snap-1", now: 1_770_000_000_000, naming: Self.naming)
        let entry = planned.entry
        #expect(planned.index.versions == [entry])
        #expect(entry.name == "Avant l’acte III")
        #expect(entry.stats.scenes == 3 && entry.stats.bytes == Double(Self.v1.utf8.count) && entry.stats.lines == Double(versionLineCount(Self.v1)))
        #expect(Self.naming.parse(fileName: entry.file)?.id == "snap-1")
        let second = try planTakeVersion(planned.index, name: "", text: "x", id: "snap-2", now: 1_770_000_100_000, defaultName: "Untitled version", naming: Self.naming)
        #expect(second.index.versions.map(\.id) == ["snap-2", "snap-1"])
        #expect(second.entry.name == "Untitled version")
    }

    @Test func theFiftyFirstVersionIsRefusedNotDroppedSilently() throws {
        var index = VersionsIndex()
        for k in 0..<maxVersions { index = try planTakeVersion(index, name: "v\(k)", text: "x", id: "snap-\(k)", now: 1_770_000_000_000 + Double(k) * 60_000, naming: Self.naming).index }
        #expect(index.versions.count == 50)
        #expect(throws: VersionError.limitReached) { try planTakeVersion(index, name: "one more", text: "x", id: "snap-x", now: 1_780_000_000_000, naming: Self.naming) }
    }

    @Test func renameMovesTheFileWhenTheSlugChangesAndKeepsIdAndDate() throws {
        let take = try planTakeVersion(VersionsIndex(), name: "First", text: "x", id: "snap-1", now: 1_770_000_000_000, naming: Self.naming)
        let renamed = try planRenameVersion(take.index, id: "snap-1", name: "Second draft", naming: Self.naming)
        #expect(renamed.from == take.entry.file && renamed.to != renamed.from && renamed.to.hasSuffix("-second-draft-snap-1.fountain"))
        #expect(renamed.index.versions[0].date == take.entry.date && renamed.index.versions[0].name == "Second draft")
        // Same slug (case only): the file stays.
        let same = try planRenameVersion(take.index, id: "snap-1", name: "FIRST", naming: Self.naming)
        #expect(same.from == same.to)
        // An empty name keeps the old one.
        #expect(try planRenameVersion(take.index, id: "snap-1", name: "   ", naming: Self.naming).index.versions[0].name == "First")
        #expect(throws: VersionError.notFound) { try planRenameVersion(take.index, id: "snap-zz", name: "x", naming: Self.naming) }
    }

    @Test func deleteRemovesTheEntryAndNamesTheFile() throws {
        let a = try planTakeVersion(VersionsIndex(), name: "A", text: "x", id: "snap-a", now: 1_770_000_000_000, naming: Self.naming)
        let b = try planTakeVersion(a.index, name: "B", text: "x", id: "snap-b", now: 1_770_000_060_000, naming: Self.naming)
        let deleted = try planDeleteVersion(b.index, id: "snap-a")
        #expect(deleted.index.versions.map(\.id) == ["snap-b"] && deleted.file == a.entry.file)
        #expect(throws: VersionError.notFound) { try planDeleteVersion(b.index, id: "snap-q") }
    }

    // MARK: Comparison

    @Test func comparisonListsModifiedAddedRemovedAndMovedScenes() {
        let now = Self.v1
            .replacingOccurrences(of: "Julie attend.", with: "Julie attend. Elle regarde l’heure.")
            .replacingOccurrences(of: "INT. CAVE - NUIT\n\nRien ne bouge.\n", with: "INT. TOIT - AUBE\n\nLe vent.\n")
        let c = VersionComparison(versionText: Self.v1, currentText: now)
        let byHeading = Dictionary(uniqueKeysWithValues: c.rows.map { ($0.heading, $0.status) })
        #expect(byHeading["INT. HALL - JOUR"] == .modified)
        #expect(byHeading["EXT. RUE - NUIT"] == .same)
        #expect(byHeading["INT. TOIT - AUBE"] == .added)
        #expect(byHeading["INT. CAVE - NUIT"] == .removed)
        #expect((c.modified, c.added, c.removed, c.moved) == (1, 1, 1, 0))
        #expect(c.linesAdded > 0 && c.linesRemoved > 0 && !c.isIdentical)
        #expect(VersionComparison(versionText: Self.v1, currentText: Self.v1).isIdentical)
    }

    @Test func aMovedSceneIsReportedAsMoved() {
        let sp = parseScreenplay(Self.v1)
        let blocks = sp.scenes.map { String(decoding: Array(Self.v1.utf16)[$0.range.from..<$0.range.to], as: UTF16.self) }
        let head = String(decoding: Array(Self.v1.utf16)[0..<sp.scenes[0].range.from], as: UTF16.self)
        let moved = head + blocks[1] + "\n\n" + blocks[0] + "\n\n" + blocks[2] + "\n"
        let c = VersionComparison(versionText: Self.v1, currentText: moved)
        #expect(c.moved >= 1 && c.modified == 0 && c.added == 0 && c.removed == 0, "\(c.rows.map { "\($0.heading):\($0.status)" })")
    }

    @Test func aModifiedSceneShowsStatusPerParagraphAndWordsMarked() {
        let now = Self.v1.replacingOccurrences(of: "On y va ?", with: "On y va maintenant ?")
        let c = VersionComparison(versionText: Self.v1, currentText: now)
        let row = c.rows.first { $0.status == .modified }!
        let p = c.paragraphs(for: row)
        #expect(p.then.map(\.status) == p.now.map(\.status).map { $0 })
        let changedThen = p.then.first { $0.status == .changed }!, changedNow = p.now.first { $0.status == .changed }!
        #expect(changedThen.words.filter(\.marked).isEmpty, "only a word was added")
        #expect(changedNow.words.filter(\.marked).map(\.text) == ["maintenant", " "])
        #expect(p.then.filter { $0.status == .same }.count == p.then.count - 1)
    }

    // MARK: Restore: ONE text edit

    @Test func restoringTheWholeVersionIsOneEditThatMakesTheTextTheVersions() {
        let now = Self.v1.replacingOccurrences(of: "Il pleut.", with: "Il neige.") + "\nEXT. TOIT - JOUR\n\nVide.\n"
        let c = VersionComparison(versionText: Self.v1, currentText: now)
        let edit = c.restoreVersionEdit()
        #expect([edit].applied(to: now) == Self.v1)
    }

    @Test(arguments: ["Il pleut.|Il neige.", "Julie attend.|Julie attend. Longtemps."])
    func restoringAModifiedSceneReplacesOnlyThatScene(change: String) throws {
        let parts = change.split(separator: "|").map(String.init)
        let now = Self.v1.replacingOccurrences(of: parts[0], with: parts[1]).replacingOccurrences(of: "Rien ne bouge.", with: "Tout bouge.")
        let c = VersionComparison(versionText: Self.v1, currentText: now)
        let row = try #require(c.rows.first { $0.status == .modified && $0.heading.contains(parts[0] == "Il pleut." ? "RUE" : "HALL") })
        let edit = try #require(c.restoreSceneEdit(for: row))
        let restored = try #require([edit].applied(to: now))
        // The scene is back as it was; the other modified scene keeps the current text.
        #expect(restored.contains(parts[0]) && !restored.contains(parts[1]))
        #expect(restored.contains("Tout bouge."))
        #expect(parseScreenplay(restored).scenes.count == 3)
    }

    @Test func restoringARemovedSceneBringsItBackInItsPlace() throws {
        let sp = parseScreenplay(Self.v1)
        let units = Array(Self.v1.utf16)
        // The current text lacks scene 2.
        let without = String(decoding: Array(units[0..<sp.scenes[1].range.from]) + Array(units[sp.scenes[2].range.from...]), as: UTF16.self)
        let c = VersionComparison(versionText: Self.v1, currentText: without)
        let row = try #require(c.rows.first { $0.status == .removed })
        #expect(row.heading == "EXT. RUE - NUIT")
        let edit = try #require(c.restoreSceneEdit(for: row))
        let restored = try #require([edit].applied(to: without))
        #expect(parseScreenplay(restored).scenes.map(\.heading) == sp.scenes.map(\.heading))
        #expect(restored == Self.v1, "the scene returns exactly where it stood")
    }

    @Test func aRemovedLastSceneIsAppendedWithABlankLine() throws {
        let sp = parseScreenplay(Self.v1)
        let without = String(decoding: Array(Self.v1.utf16)[0..<sp.scenes[2].range.from], as: UTF16.self)
        let c = VersionComparison(versionText: Self.v1, currentText: without)
        let row = try #require(c.rows.first { $0.status == .removed })
        let edit = try #require(c.restoreSceneEdit(for: row))
        let restored = try #require([edit].applied(to: without))
        #expect(parseScreenplay(restored).scenes.map(\.heading) == sp.scenes.map(\.heading))
        #expect(restored.hasSuffix("INT. CAVE - NUIT\n\nRien ne bouge.\n"))
    }

    @Test func nothingToRestoreForSameAddedOrMovedScenes() {
        let now = Self.v1 + "\nEXT. TOIT - JOUR\n\nVide.\n"
        let c = VersionComparison(versionText: Self.v1, currentText: now)
        for row in c.rows where row.status == .same || row.status == .added { #expect(c.restoreSceneEdit(for: row) == nil) }
    }

    @Test func crlfTextsRestoreWithTheirOwnLineEndings() throws {
        let crlf = Self.v1.replacingOccurrences(of: "\n", with: "\r\n")
        let now = crlf.replacingOccurrences(of: "Il pleut.", with: "Il neige.")
        let c = VersionComparison(versionText: crlf, currentText: now)
        #expect([c.restoreVersionEdit()].applied(to: now) == crlf)
        let row = try #require(c.rows.first { $0.status == .modified })
        let edit = try #require(c.restoreSceneEdit(for: row))
        #expect([edit].applied(to: now) == crlf)
    }
}
