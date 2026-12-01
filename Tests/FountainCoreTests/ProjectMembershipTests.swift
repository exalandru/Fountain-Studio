import CryptoKit
import Foundation
import Testing

import FountainCore

// Projects, plan Step 1: bible relations, the bible's own format constant, project membership and
// the project locator.

// MARK: Bible `migrated` records (step 3b fix-up)

@Suite struct BibleMigratedRecordsTests {
    private let sha = String(repeating: "ab", count: 32)
    private func decode(_ text: String) throws -> BibleFile { try BibleFile(decoding: text) }
    private func file(_ migrated: String) -> String { "{\"format\":1,\"entries\":[],\"migrated\":\(migrated)}" }
    private func record(_ script: String, _ hash: String) -> String { "{\"script\":\(q(script)),\"sha256\":\(q(hash))}" }

    @Test func migratedIsAbsentFromTheBytesWhenEmptyAndRoundTrips() throws {
        #expect(!BibleFile().encoded().contains("migrated"))
        #expect(try decode(file("[]")).encoded() == BibleFile().encoded())
        let bible = BibleFile(migrated: [
            BibleMigrationRecord(script: "Main/a.fountain", sha256: sha),
            BibleMigrationRecord(script: "b.fountain", sha256: String(repeating: "0f", count: 32)),
        ])
        let text = bible.encoded()
        #expect(text.contains("\"migrated\""))
        let again = try decode(text)
        #expect(again == bible && again.encoded() == text)
        #expect(try JSONDecoder().decode(BibleFile.self, from: JSONEncoder().encode(bible)) == bible)
        #expect(again.extra.keys.isEmpty, "migrated is a known field, not an unknown one")
    }

    @Test func invalidRecordsAreDroppedAndTheRestKept() throws {
        let upper = String(repeating: "AB", count: 32)
        let list = [
            record("ok.fountain", sha),
            record("ok.fountain", sha),                                    // duplicate
            record("../out.fountain", sha), record("/abs.fountain", sha),  // path rule of SourceRef.script
            record("noext", sha), record("", sha),
            record("x.fountain", String(repeating: "a", count: 63)),       // too short
            record("x.fountain", String(repeating: "a", count: 65)),       // too long
            record("x.fountain", upper),                                   // not lowercase
            record("x.fountain", String(repeating: "g", count: 64)),       // not hex
            "{\"script\":\"y.fountain\"}", "{\"sha256\":\(q(sha))}", "7", "null", "[]",
            record("other.fountain", sha),                                 // same hash, other script: kept
            record("ok.fountain", String(repeating: "cd", count: 32)),     // same script, other hash: kept
        ].joined(separator: ",")
        let bible = try decode(file("[\(list)]"))
        #expect(bible.migrated.map(\.script) == ["ok.fountain", "other.fountain", "ok.fountain"], "\(bible.migrated)")
        for wrong in ["{}", "\"x\"", "7", "null", "true"] { #expect(try decode(file(wrong)).migrated.isEmpty, "\(wrong)") }
    }

    @Test func migratedIsLimitedToAThousand() throws {
        func count(_ n: Int) throws -> Int {
            let list = (0..<n).map { record("s\($0).fountain", sha) }.joined(separator: ",")
            return try decode(file("[\(list)]")).migrated.count
        }
        #expect(try count(1000) == 1000 && count(1001) == 1000)
        let kept = try decode(file("[\((0..<1001).map { record("s\($0).fountain", sha) }.joined(separator: ","))]"))
        #expect(kept.migrated.last?.script == "s999.fountain", "the first 1 000 candidates are read")
        let over = BibleFile(migrated: (0..<1200).map { BibleMigrationRecord(script: "s\($0).fountain", sha256: sha) })
        #expect(try decode(over.encoded()).migrated.count == 1000, "never written past the limit")
    }

    @Test func aRootThatCarriesUnknownFieldsKeepsThemBesideMigrated() throws {
        let bible = try decode("{\"format\":1,\"entries\":[],\"note\":\"kept\",\"migrated\":[\(record("a.fountain", sha))]}")
        #expect(bible.migrated.count == 1 && bible.extra.keys == ["note"])
        #expect(try decode(bible.encoded()) == bible)
    }
}

// MARK: Bible relations and the bible's own format version

@Suite struct BibleRelationsTests {
    private func decode(_ text: String) throws -> BibleFile { try BibleFile(decoding: text) }
    private func entry(_ id: String, relations: String? = nil) -> String {
        "{\"id\":\(q(id)),\"kind\":\"character\",\"name\":\"N \(id)\"\(relations.map { ",\"relations\":\($0)" } ?? "")}"
    }
    private func file(_ entries: String...) -> String { "{\"format\":1,\"entries\":[\(entries.joined(separator: ","))]}" }
    private func relations(_ list: String) throws -> [BibleRelation] {
        try decode(file(entry("a", relations: list))).entries[0].relations
    }

    @Test func relationsAreOptionalAndAbsentBytesStayAbsent() throws {
        let bible = try decode(file(entry("a")))
        #expect(bible.entries[0].relations.isEmpty)
        #expect(!bible.encoded().contains("relations"), "an entry without relations is written as before")
        #expect(try decode(file(entry("a", relations: "[]"))).encoded() == bible.encoded())
    }

    @Test func roundTrips() throws {
        let original = BibleFile(entries: [
            BibleEntry(
                id: "a", kind: .character, name: "Alice",
                relations: [BibleRelation(target: "b", text: "sister of"), BibleRelation(target: "c")]),
            BibleEntry(id: "b", kind: .character, name: "Bea"),
        ])
        let text = original.encoded()
        let back = try decode(text)
        #expect(back == original && back.encoded() == text)
        #expect(try JSONDecoder().decode(BibleFile.self, from: try JSONEncoder().encode(original)) == original)
        let out = try jparse(text).objectValue?["entries"]?.arrayValue?[0].objectValue?["relations"]
        #expect(out == (try jparse("[{\"target\":\"b\",\"text\":\"sister of\"},{\"target\":\"c\",\"text\":\"\"}]")))
    }

    @Test func aRelationToItselfOrARepeatedTargetIsDropped() throws {
        let r = try relations("[{\"target\":\"a\",\"text\":\"self\"},{\"target\":\"b\",\"text\":\"first\"},{\"target\":\"b\",\"text\":\"again\"},{\"target\":\"c\",\"text\":\"c\"}]")
        #expect(r.map(\.target) == ["b", "c"])
        #expect(r[0].text == "first")
    }

    @Test func aMissingTargetSheetIsKeptResolutionIsTheUIs() throws {
        let bible = try decode(file(entry("a", relations: "[{\"target\":\"ghost\",\"text\":\"gone\"}]")))
        #expect(bible.entries.count == 1)
        #expect(bible.entries[0].relations == [BibleRelation(target: "ghost", text: "gone")])
        #expect(try decode(bible.encoded()) == bible)
    }

    @Test func malformedRelationsAreDropped() throws {
        let r = try relations("[\"x\",null,7,[],{},{\"target\":4},{\"target\":\"bad id\"},{\"target\":\"\"},{\"text\":\"no target\"},{\"target\":\"ok\",\"text\":5}]")
        #expect(r == [BibleRelation(target: "ok", text: "")])
        for wrong in ["{}", "\"x\"", "7", "null", "true"] { #expect(try relations(wrong).isEmpty, "\(wrong)") }
    }

    @Test func relationLimits() throws {
        func text(_ n: Int) throws -> Int { try units(relations("[{\"target\":\"b\",\"text\":\"\(R("t", n))\"}]")[0].text) }
        #expect(try text(300) == 300 && text(301) == 300)
        func count(_ n: Int) throws -> Int { try relations(jarr((0..<n).map { "{\"target\":\"t\($0)\"}" })).count }
        #expect(try count(50) == 50 && count(51) == 50)
    }

    @Test func relationsKeepUnknownFields() throws {
        let first = try decode(file(entry("a", relations: "[{\"target\":\"b\",\"text\":\"t\",\"since\":{\"year\":[1987]}}]")))
        let second = try decode(first.encoded())
        #expect(second == first)
        #expect(first.entries[0].relations[0].extra.keys == ["since"])
    }

    @Test func theElectronReaderDoesNotInterpretRelations() throws {
        let old = "{\"version\":1,\"entries\":[{\"id\":\"a\",\"kind\":\"character\",\"name\":\"A\",\"aliases\":[],\"image\":null,\"fields\":{},\"draftedAt\":null,\"updatedAt\":1,\"relations\":[{\"target\":\"b\"}]}]}"
        let parsed = ElectronBible.parse(old)
        #expect(parsed.entries.count == 1)
        #expect(parsed.entries[0].relations.isEmpty)
        #expect(ElectronImport.bible(from: parsed).encoded().contains("relations") == false)
    }

    @Test func theBibleGatesOnItsOwnFormatVersion() {
        #expect(throws: CompanionError.newerFormat(2)) { try decode("{\"format\":\(bibleFormatVersion + 1),\"entries\":[]}") }
        #expect(throws: Never.self) { try decode("{\"format\":\(bibleFormatVersion),\"entries\":[]}") }
        #expect(BibleFile().encoded() == "{\n  \"entries\": [],\n  \"format\": 1\n}\n")
    }

    /// The constant change is invisible in the bytes: every Electron bible fixture, read as the importer
    /// does and read directly as a companion file, written in file order and in canonical order, hashes to
    /// the value recorded BEFORE `bibleFormatVersion` replaced `companionFormatVersion` in the codec.
    @Test func bibleBytesOfEveryFixtureAreUnchanged() throws {
        var out = ""
        let names = CompanionResources.names("json", in: "electron", "bible")
        #expect(names.count == 20)
        for name in names {
            let text = try CompanionResources.text("electron", "bible", file: "\(name).json")
            let file = BibleFile(entries: ElectronBible.parse(text).entries)
            out += "== \(name) import\n" + file.encoded()
            out += "== \(name) ordered\n" + file.canonicallyOrdered().encoded()
            do {
                out += "== \(name) direct\n" + (try BibleFile(decoding: text)).encoded()
            } catch {
                out += "== \(name) direct error \(error)\n"
            }
            do { _ = try BibleFile(decoding: "{\"format\":2,\"entries\":[]}") } catch { out += "newer: \(error)\n" }
        }
        let digest = SHA256.hash(data: Data(out.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "6583b96db527f187c86407ae3f2932d0dd00d788f666e4bb200d5c740ca81b1e")
    }
}

// MARK: Membership

@Suite struct ProjectMembershipTests {
    private func file(_ path: String, hidden: Bool = false, symlink: Bool = false) -> ProjectEntry {
        ProjectEntry(components: path.split(separator: "/").map(String.init), isSymlink: symlink, isHidden: hidden)
    }
    private func dir(_ path: String, hidden: Bool = false, package: Bool = false, symlink: Bool = false) -> ProjectEntry {
        ProjectEntry(
            components: path.split(separator: "/").map(String.init), isDirectory: true, isSymlink: symlink,
            isPackage: package, isHidden: hidden)
    }

    /// One synthetic tree with every case of I-P2.
    private var tree: [ProjectEntry] {
        [
            dir("Root.fountainproject"), file("Root.fountainproject/manifest.json"), file("Root.fountainproject/bible.json"),
            file("Zeta.fountain"), file("Intro.fountain"), file("Alpha 10.fountain"), file("Alpha 2.fountain"),
            file("readme.txt"), file(".DS_Store", hidden: true),
            dir("Main story"), file("Main story/Pilot.fountain"),
            dir("Main story/Pilot.fountainstudio"), file("Main story/Pilot.fountainstudio/script.json"),
            dir("Main story/Pilot.fountainstudio/versions"), file("Main story/Pilot.fountainstudio/versions/v1.fountain"),
            dir("Main story/Pilot.fountainstudio/backups"), file("Main story/Pilot.fountainstudio/backups/b1.fountain"),
            dir("Spin-off"), file("Spin-off/Ep. 10.fountain"), file("Spin-off/Ep. 2.fountain"), file("Spin-off/Ep. 1.fountain"),
            dir("Spin-off/Season 2"), file("Spin-off/Season 2/Ep. 3.fountain"),
            dir("Spin-off/Season 2/Extras"), file("Spin-off/Season 2/Extras/Deleted.fountain"),
            dir(".hidden", hidden: true), file(".hidden/a.fountain"),
            file("flagged.fountain", hidden: true),
            dir("Notes.rtfd", package: true), file("Notes.rtfd/x.fountain"),
            file("link.fountain", symlink: true),
            ProjectEntry(components: ["linkdir"], isDirectory: false, isSymlink: true), file("linkdir/sub.fountain"),
            dir("Other"), dir("Other/Side.fountainproject"), file("Other/Side.fountainproject/manifest.json"),
            file("Other/Side.fountain"), dir("Other/deep"), file("Other/deep/x.fountain"),
            dir("X.fountainstudio"), file("X.fountainstudio/Stray.fountain"),
        ]
    }

    @Test func scriptsAreSortedByCollectionThenLocalizedName() {
        let m = ProjectMembership.resolve(entries: tree)
        // Within a collection: by file name, numbers by value ("Ep. 2" < "Ep. 3" < "Ep. 10", "Deleted" first).
        #expect(m.members.map(\.relativePath) == [
            "Alpha 2.fountain", "Alpha 10.fountain", "Intro.fountain", "Zeta.fountain",
            "Main story/Pilot.fountain",
            "Spin-off/Season 2/Extras/Deleted.fountain", "Spin-off/Ep. 1.fountain", "Spin-off/Ep. 2.fountain",
            "Spin-off/Season 2/Ep. 3.fountain", "Spin-off/Ep. 10.fountain",
        ])
        #expect(m.members.map(\.collection) == [nil, nil, nil, nil, "Main story", "Spin-off", "Spin-off", "Spin-off", "Spin-off", "Spin-off"])
    }

    @Test func versionsBackupsHiddenPackagesSymlinksAndNestedProjectsAreNeverScripts() {
        let paths = Set(ProjectMembership.resolve(entries: tree).members.map(\.relativePath))
        for forbidden in [
            "Main story/Pilot.fountainstudio/versions/v1.fountain", "Main story/Pilot.fountainstudio/backups/b1.fountain",
            ".hidden/a.fountain", "flagged.fountain", "Notes.rtfd/x.fountain", "link.fountain", "linkdir/sub.fountain",
            "Other/Side.fountain", "Other/deep/x.fountain", "X.fountainstudio/Stray.fountain",
        ] { #expect(!paths.contains(forbidden), "\(forbidden)") }
        #expect(paths.count == 10)
    }

    @Test func eachExcludedSubtreeIsReportedOnceAtItsTopWithItsReason() {
        let excluded = ProjectMembership.resolve(entries: tree).excluded
        #expect(excluded == [
            ProjectExclusion(path: "Root.fountainproject", reason: .projectFolder),
            ProjectExclusion(path: "Main story/Pilot.fountainstudio", reason: .companionFolder),
            ProjectExclusion(path: ".hidden", reason: .hidden),
            ProjectExclusion(path: "flagged.fountain", reason: .hidden),
            ProjectExclusion(path: "Notes.rtfd", reason: .package),
            ProjectExclusion(path: "link.fountain", reason: .symlink),
            ProjectExclusion(path: "linkdir", reason: .symlink),
            ProjectExclusion(path: "Other", reason: .nestedProject),
            ProjectExclusion(path: "X.fountainstudio", reason: .companionFolder),
        ])
    }

    @Test func aListingWithoutDirectoryEntriesIsJudgedByNames() {
        let m = ProjectMembership.resolve(entries: [
            file("A.fountain"), file("Main/B.fountain"), file("Main/B.fountainstudio/versions/v.fountain"),
            file(".git/x.fountain"), file("P.fountainproject/manifest.json"), file("Main/.hidden/y.fountain"),
        ])
        #expect(m.members.map(\.relativePath) == ["A.fountain", "Main/B.fountain"])
        #expect(m.excluded == [
            ProjectExclusion(path: "Main/B.fountainstudio", reason: .companionFolder),
            ProjectExclusion(path: ".git", reason: .hidden),
            ProjectExclusion(path: "P.fountainproject", reason: .projectFolder),
            ProjectExclusion(path: "Main/.hidden", reason: .hidden),
        ])
    }

    @Test func aNestedProjectOwnsItsWholeSubtreeNotItsSiblings() {
        let m = ProjectMembership.resolve(entries: [
            dir("Sub"), dir("Sub/Inner.fountainproject"), file("Sub/a.fountain"), dir("Sub/deeper"), file("Sub/deeper/b.fountain"),
            dir("Sibling"), file("Sibling/c.fountain"), file("top.fountain"),
        ])
        #expect(m.members.map(\.relativePath) == ["top.fountain", "Sibling/c.fountain"])
        #expect(m.excluded == [ProjectExclusion(path: "Sub", reason: .nestedProject)])
    }

    @Test func theRootsOwnProjectFolderDoesNotExcludeTheRoot() {
        let m = ProjectMembership.resolve(entries: [dir("R.fountainproject"), file("a.fountain"), file("R.fountainproject/old.fountain")])
        #expect(m.members.map(\.relativePath) == ["a.fountain"])
    }

    @Test func onlyExactFountainRegularFilesAreScripts() {
        let m = ProjectMembership.resolve(entries: [
            file("a.fountain"), file("b.txt"), file("c.fountain.bak"), file("d.FOUNTAIN"), file(".fountain"), dir("e.fountain"),
            file("e.fountain/inside.fountain"), file("f"),
        ])
        #expect(m.members.map(\.relativePath) == ["a.fountain", "e.fountain/inside.fountain"])
        #expect(m.members[1].collection == "e.fountain")
    }

    @Test func emptyAndEmptyComponentEntriesAreHarmless() {
        #expect(ProjectMembership.resolve(entries: []) == ProjectMembership())
        #expect(ProjectMembership.resolve(entries: [ProjectEntry(components: [])]) == ProjectMembership())
    }

    @Test func everyReasonHasAWitnessInTheTree() {
        let reasons = Set(ProjectMembership.resolve(entries: tree).excluded.map(\.reason))
        #expect(reasons == Set(ProjectExclusionReason.allCases))
    }
}

// MARK: Locator

@Suite struct ProjectLocatorTests {
    private func chain(_ levels: [String]...) -> [ProjectAncestor] { levels.map { ProjectAncestor(projectFolders: $0) } }

    @Test func theNearestFolderThatHoldsAProjectWins() {
        #expect(ProjectLocator.locate(ancestors: chain(["Inner.fountainproject"], ["Outer.fountainproject"])) == .project(rootIndex: 0))
        #expect(ProjectLocator.locate(ancestors: chain([], ["Mid.fountainproject"], ["Outer.fountainproject"])) == .project(rootIndex: 1))
        #expect(ProjectLocator.locate(ancestors: chain([], [], ["Top.fountainproject"])) == .project(rootIndex: 2))
    }

    @Test func twoProjectsInTheNearestFolderAreAmbiguousAndTheWalkStops() {
        #expect(ProjectLocator.locate(ancestors: chain(["A.fountainproject", "B.fountainproject"], ["Outer.fountainproject"])) == .ambiguous(rootIndex: 0))
        #expect(ProjectLocator.locate(ancestors: chain([], ["A.fountainproject", "B.fountainproject"], ["Outer.fountainproject"])) == .ambiguous(rootIndex: 1))
        // A one-project folder nearer than the ambiguous one still wins.
        #expect(ProjectLocator.locate(ancestors: chain(["A.fountainproject"], ["B.fountainproject", "C.fountainproject"])) == .project(rootIndex: 0))
    }

    @Test func noProjectIsLoose() {
        #expect(ProjectLocator.locate(ancestors: []) == .loose)
        #expect(ProjectLocator.locate(ancestors: chain([], [], [])) == .loose)
    }

    @Test func onlyFountainprojectNamesCount() {
        #expect(ProjectLocator.locate(ancestors: chain(["notes.txt", "A.fountainstudio"], ["P.fountainproject"])) == .project(rootIndex: 1))
        #expect(ProjectLocator.locate(ancestors: chain(["x", "A.fountainproject"])) == .project(rootIndex: 0))
        #expect(ProjectLocator.locate(ancestors: chain(["x", "y"])) == .loose)
    }
}
