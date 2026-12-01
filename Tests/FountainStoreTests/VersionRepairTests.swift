import Foundation
import FountainCore
import Testing
@testable import FountainStore

/// Every case of `test/unit/snapshot-repair.test.ts` (M3: a damaged index must not hide intact `.fountain` files, and
/// repair rebuilds only demonstrable identity from file names + bytes), as table tests over the real folder.
@Suite(.serialized) struct VersionRepairTests {
    static let source = "INT. LAB - NIGHT\n\nAlice waits.\n"
    static let naming = VersionNaming(timeZone: TimeZone(identifier: "Europe/Paris")!)

    struct Fixture {
        let dir: URL
        let layout: CompanionLayout
        var versions: URL { layout.versionsFolder }
        var index: URL { layout.versionsIndexFile }

        init() throws {
            dir = try Scratch.directory()
            layout = CompanionLayout(script: dir.appendingPathComponent("story.fountain"))
        }

        /// What a take does: the file, then the index with the new entry in front (the Store's own writes).
        @discardableResult
        func take(_ name: String, _ text: String = VersionRepairTests.source, at ms: Double) throws -> VersionEntry {
            var set = CompanionStore.load(layout).set
            let planned = try planTakeVersion(set.versions, name: name, text: text, id: "snap-\(UUID().uuidString.lowercased())", now: ms, naming: VersionRepairTests.naming)
            var changes = CompanionFileChanges()
            changes.writes.append((path: "versions/" + planned.entry.file, data: Data(text.utf8)))
            set.versions = planned.index
            try CompanionStore.write(set, dirty: .versions, changes: changes, to: layout, io: StoreIO())
            return planned.entry
        }

        func write(_ name: String, _ text: String, in folder: URL? = nil) throws {
            let dir = folder ?? versions
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }

        func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []).sorted() }
        func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }
        func inspect() -> VersionCatalog { VersionStore.inspect(layout, naming: VersionRepairTests.naming) }
        func repair() throws -> VersionCatalog { try VersionStore.repair(layout, io: StoreIO(), naming: VersionRepairTests.naming) }
        func cleanup() { try? FileManager.default.removeItem(at: dir) }
    }

    // MARK: parseSnapshotFileName

    @Test func aTakenVersionsFileNameRoundTripsThroughParse() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("avant acte III", at: 1_770_000_000_000)
        let parsed = try #require(Self.naming.parse(fileName: entry.file))
        #expect(parsed.id == entry.id)
        #expect(Self.naming.fileName(id: parsed.id, name: parsed.name, createdAt: parsed.createdAt) == entry.file)
    }

    @Test(arguments: ["notes.fountain", "20260101-1200-hello.fountain", "20260101-1200-x-snap-abc", ".20260101-1200-x-snap-abc.fountain", "a/b-snap-abc.fountain"])
    func unknownOrphansThatDoNotEncodeASnapIdAreRejected(name: String) {
        #expect(Self.naming.parse(fileName: name) == nil)
    }

    // MARK: Diagnose

    @Test func aHealthyEmptyHistoryIsNotACorruptIndex() throws {
        let f = try Fixture(); defer { f.cleanup() }
        #expect(f.inspect() == VersionCatalog(status: .ok, versions: [], issues: []))
        try FileManager.default.createDirectory(at: f.versions, withIntermediateDirectories: true)
        #expect(f.inspect() == VersionCatalog(status: .ok, versions: [], issues: []))
    }

    @Test func aCorruptIndexIsRepairableAndListsTheRecoverableVersionsWithoutTrustingThem() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("keep", at: 1_770_000_000_000)
        try Data("{ not json".utf8).write(to: f.index)
        let catalog = f.inspect()
        #expect(catalog.status == .repairable)
        #expect(catalog.versions.map(\.id) == [entry.id])
        #expect(catalog.issues.contains(.indexUnreadable))
        // Fail closed: the document's trusted list stays empty until the repair, and it says why.
        let loaded = CompanionStore.load(f.layout)
        #expect(loaded.set.versions.versions.isEmpty)
        #expect({ if case .damaged = loaded.set.health(.versionsIndex) { return true } else { return false } }())
    }

    @Test func diagnosingNeverRewritesTheIndex() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("keep", at: 1_770_000_000_000)
        try Data("{ not json".utf8).write(to: f.index)
        _ = f.inspect()
        #expect(f.read(f.index) == "{ not json")
        #expect(f.names().contains(".damaged") == false && !f.names().contains("index.json.damaged"))
        #expect(VersionStore.text(of: entry.file, in: f.layout) == Self.source)
    }

    @Test(arguments: ["{ broken", "null", "[]", "{\"format\":1}", "{\"format\":1,\"versions\":3}"])
    func everyKindOfDamagedIndexIsClassifiedAndRepairable(damage: String) throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.take("one", at: 1_770_000_000_000)
        try Data(damage.utf8).write(to: f.index)
        let catalog = f.inspect()
        #expect(catalog.status == .repairable, "\(damage)")
        #expect(catalog.issues.contains(.indexUnreadable) || catalog.issues.contains(.indexInvalidSchema), "\(damage): \(catalog.issues)")
    }

    @Test func aMissingIndexBesideIntactFilesIsRepairable() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("solo", at: 1_770_000_000_000)
        try FileManager.default.removeItem(at: f.index)
        let catalog = f.inspect()
        #expect(catalog.status == .repairable)
        #expect(catalog.issues.contains(.indexMissing))
        #expect(catalog.versions.first?.id == entry.id)
    }

    @Test func metadataMismatchIsReportedAndNeverNormalisedOnInspect() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("meta", at: 1_770_000_000_000)
        var set = CompanionStore.load(f.layout).set
        set.versions.versions[0].stats = VersionStats(bytes: 1, lines: 1, scenes: 99)
        try CompanionStore.write(set, dirty: .versions, to: f.layout, io: StoreIO())
        let before = f.read(f.index)
        let catalog = f.inspect()
        #expect(catalog.status == .ok)
        #expect(catalog.issues.contains(.metadataMismatch(id: entry.id, file: entry.file)))
        #expect(catalog.versions.first?.stats.scenes == 99)
        #expect(f.read(f.index) == before && before?.contains("\"scenes\": 99") == true)
    }

    // MARK: Repair

    @Test func repairingAnUnreadableIndexKeepsTheIdsAndLeavesTheDamagedCopy() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let first = try f.take("one", at: 1_770_000_000_000)
        let second = try f.take("two", Self.source + "\nEXT. STREET - DAY\n", at: 1_770_000_060_000)
        try Data("{ broken".utf8).write(to: f.index)
        let repaired = try f.repair()
        #expect(repaired.status == .ok)
        #expect(repaired.versions.map(\.id) == [second.id, first.id], "newest first")
        #expect(repaired.versions.last?.stats.scenes == 1 && repaired.versions.first?.stats.scenes == 2, "stats measured from the files")
        #expect(f.read(f.versions.appendingPathComponent("index.json.damaged")) == "{ broken")
        #expect(CompanionStore.load(f.layout).set.versions.versions.map(\.id) == [second.id, first.id])
        #expect(VersionStore.text(of: first.file, in: f.layout) == Self.source)
    }

    @Test func aStrayFileThatProvesNothingIsNeverAdopted() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.take("real", at: 1_770_000_000_000)
        try f.write("stray-notes.fountain", "NOT A SNAP\n")
        try Data("{ broken".utf8).write(to: f.index)
        let repaired = try f.repair()
        #expect(repaired.versions.count == 1)
        #expect(f.names().contains("stray-notes.fountain"))
        #expect(repaired.issues.contains(.orphanUnknown(file: "stray-notes.fountain")))
    }

    @Test func aProductionRevisionKeepsItsVersionThroughCorruptThenRepair() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("lock", at: 1_770_000_000_000)
        var set = CompanionStore.load(f.layout).set
        set.project.revision.versionId = entry.id
        set.project.revision.lockedAt = entry.date
        try CompanionStore.write(set, dirty: .project, to: f.layout, io: StoreIO())
        try Data("null".utf8).write(to: f.index)
        // Damaged: the lock cannot be resolved (the script reads as unlocked, as `validatePdfRevisionBaseline` refused).
        let damaged = CompanionStore.load(f.layout).set
        #expect(damaged.versions.versions.isEmpty && damaged.project.revision.versionId == entry.id)
        _ = try f.repair()
        let healed = CompanionStore.load(f.layout).set
        #expect(healed.versions.versions.map(\.id) == [entry.id])
        #expect(healed.project.revision.versionId == entry.id && healed.versions.versions.contains { $0.id == healed.project.revision.versionId })
    }

    @Test func repairRefusesToInventAnEmptyHistoryWhenTheFilesAreAmbiguous() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("keep", at: 1_770_000_000_000)
        let damage = "{ broken-atomic"
        try Data(damage.utf8).write(to: f.index)
        // A second file with the SAME id and another stamp: both are left out (the identity is ambiguous).
        let twin = Self.naming.fileName(id: entry.id, name: "dup", createdAt: entry.date + 60_000)
        try f.write(twin, "INT. OTHER - DAY\n")
        #expect(throws: VersionError.repairFailed) { try f.repair() }
        #expect(f.read(f.index) == damage)
        #expect(!f.names().contains("index.json.damaged"))
        #expect(f.names().filter { $0.hasSuffix(".fountain") }.count >= 2)
        let catalog = f.inspect()
        #expect(catalog.issues.contains(.duplicateId(id: entry.id, file: entry.file)) && catalog.issues.contains(.duplicateId(id: entry.id, file: twin)))
    }

    @Test func aSecondRepairNeverOverwritesTheFirstDamagedCopy() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.take("once", at: 1_770_000_000_000)
        try Data("{ first-damage".utf8).write(to: f.index)
        _ = try f.repair()
        let damagedCopy = f.versions.appendingPathComponent("index.json.damaged")
        #expect(f.read(damagedCopy) == "{ first-damage")
        try Data("{ second-damage".utf8).write(to: f.index)
        _ = try f.repair()
        #expect(f.read(damagedCopy) == "{ first-damage")
    }

    @Test func versionChangesAreRefusedWhileTheIndexIsDamagedAndWorkAfterRepair() throws {
        // The native equivalent of "Save As is refused while the index is damaged, then allowed": the Store never overwrites a
        // damaged index (`damagedVersionsIndex`); once repaired, version changes go through.
        let f = try Fixture(); defer { f.cleanup() }
        let entry = try f.take("bundle", at: 1_770_000_000_000)
        try Data("{ broken".utf8).write(to: f.index)
        var set = CompanionStore.load(f.layout).set
        set.versions.versions.insert(entry, at: 0)
        #expect(throws: CompanionStoreError.damagedVersionsIndex) { try CompanionStore.write(set, dirty: .versions, to: f.layout, io: StoreIO()) }
        #expect(f.read(f.index) == "{ broken")
        _ = try f.repair()
        var healed = CompanionStore.load(f.layout).set
        let next = try planTakeVersion(healed.versions, name: "after", text: Self.source, id: "snap-after", now: 1_770_000_120_000, naming: Self.naming)
        healed.versions = next.index
        try CompanionStore.write(healed, dirty: .versions, to: f.layout, io: StoreIO())
        #expect(CompanionStore.load(f.layout).set.versions.versions.map(\.id) == ["snap-after", entry.id])
    }

    @Test func aNewerFormatIndexIsRefusedNotRepaired() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.take("x", at: 1_770_000_000_000)
        try Data("{\"format\":3,\"versions\":[]}".utf8).write(to: f.index)
        #expect(throws: VersionError.repairFailed) { try f.repair() }
        #expect(f.read(f.index) == "{\"format\":3,\"versions\":[]}")
    }

    @Test func aFailedWriteOfTheRepairedIndexPutsTheDamagedBytesBack() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.take("x", at: 1_770_000_000_000)
        try Data("{ broken".utf8).write(to: f.index)
        // Fault the write of the new index (kill from the second primitive of the repair on).
        let faults = Faults(.kill(2))
        #expect(throws: (any Error).self) { try VersionStore.repair(f.layout, io: faults.io(), naming: Self.naming) }
        #expect(f.read(f.index) == "{ broken", "the previous index is intact")
    }
}
