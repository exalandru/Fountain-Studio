import Foundation
import FountainCore
import Testing
@testable import FountainStore

@Suite struct ElectronMigrationTests {
    static let utc = TimeZone(identifier: "UTC")!

    static func fixture(_ path: String) throws -> Data {
        try Data(contentsOf: Bundle.module.resourceURL!.appendingPathComponent("Fixtures/electron/" + path))
    }

    /// A script with the Electron companions the owner's real data has: appdata, bible + pictures, snapshots + files, .bak chain.
    static func makeElectronScript(in dir: URL, name: String = "The Last Signal.fountain") throws -> URL {
        let script = dir.appendingPathComponent(name)
        try bytes("INT. A - DAY\n\nHello.\n").write(to: script)
        try bytes("old1").write(to: dir.appendingPathComponent(name + ".bak"))
        try fixture("appdata/valid-full.json").write(to: dir.appendingPathComponent(name + ".appdata.json"))
        try fixture("bible/images.json").write(to: dir.appendingPathComponent(name + ".bible.json"))
        let images = dir.appendingPathComponent(name + ".bible.images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data([0x52, 0x49, 0x46, 0x46]).write(to: images.appendingPathComponent("bib-1.webp"))
        let snaps = dir.appendingPathComponent(name + ".snapshots")
        try FileManager.default.createDirectory(at: snaps, withIntermediateDirectories: true)
        let index = try fixture("snapshots/valid.json")
        try index.write(to: snaps.appendingPathComponent("index.json"))
        let naming = VersionNaming.electron(timeZone: utc)
        for (id, n, at) in [("snap-3", "Version producteur", 1_785_000_000_000.0), ("snap-2", "Réécriture — séquence 12", 1_780_000_000_000.0), ("snap-1", "Avant l’acte III", 1_770_000_000_000.0)] {
            try bytes("version \(id)\n").write(to: snaps.appendingPathComponent(naming.fileName(id: id, name: n, createdAt: at)))
        }
        return script
    }

    @Test func importsTheSidecarsIntoTheNewFolderAndTouchesNothingOld() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let script = try Self.makeElectronScript(in: dir)
        let before = Scratch.snapshot(dir)
        let io = StoreIO()
        let outcome = try #require(ElectronMigration.importIfNeeded(script: script, io: io, timeZone: Self.utc))
        #expect(outcome.wrote && outcome.writeError == nil)
        #expect(outcome.versions == 3 && outcome.sheets > 0 && outcome.pictures == 1)
        let layout = CompanionLayout(script: script)
        let (set, _) = CompanionStore.load(layout)
        #expect(set.health.values.allSatisfy { $0 == .ok } && set.health.count == 3)
        #expect(set.versions.versions.map(\.id) == ["snap-3", "snap-2", "snap-1"])
        #expect(try Data(contentsOf: layout.bibleFolder.appendingPathComponent("bib-1.webp")) == Data([0x52, 0x49, 0x46, 0x46]))
        for v in set.versions.versions { #expect(try Data(contentsOf: layout.versionsFolder.appendingPathComponent(v.file)) == bytes("version \(v.id)\n")) }
        // Old files: not one byte changed, none removed (only the new folder is added).
        let after = Scratch.snapshot(dir)
        for (path, data) in before { #expect(after[path] == data, "\(path) changed") }
        #expect(after.keys.filter { !before.keys.contains($0) }.allSatisfy { $0.hasPrefix("/The Last Signal.fountainstudio/") })
        // The report mirrors what the importer found: the dangling picture references of that fixture.
        #expect(!outcome.report.isEmpty)
        // A second open finds the folder: nothing to import.
        #expect(ElectronMigration.importIfNeeded(script: script, io: StoreIO(), timeZone: Self.utc) == nil)
    }

    @Test func nothingToDoWithoutSidecarsOrWithAFolderAlready() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("p.fountain"); try bytes("x").write(to: plain)
        try bytes("x").write(to: dir.appendingPathComponent("p.fountain.bak"))   // the .bak chain alone is not companion data
        #expect(ElectronMigration.importIfNeeded(script: plain, io: StoreIO()) == nil)
        let script = try Self.makeElectronScript(in: dir, name: "q.fountain")
        try FileManager.default.createDirectory(at: CompanionLayout(script: script).folder, withIntermediateDirectories: true)
        #expect(ElectronMigration.importIfNeeded(script: script, io: StoreIO()) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: CompanionLayout(script: script).folder.path).isEmpty)
    }

    @Test func anUnreadableFileIsReportedAndTheRestIsImported() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let script = try Self.makeElectronScript(in: dir)
        try Self.fixture("appdata/truncated.json").write(to: dir.appendingPathComponent(script.lastPathComponent + ".appdata.json"))
        let outcome = try #require(ElectronMigration.importIfNeeded(script: script, io: StoreIO(), timeZone: Self.utc))
        #expect(outcome.report.items.contains { $0.source == .appdata && $0.kind == .unreadableFile })
        let layout = CompanionLayout(script: script)
        #expect(!FileManager.default.fileExists(atPath: layout.projectFile.path))
        #expect(FileManager.default.fileExists(atPath: layout.bibleFile.path))
        #expect(outcome.versions == 3)
    }

    @Test func aPictureThatIsALinkIsNotFollowed() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let script = try Self.makeElectronScript(in: dir)
        let target = dir.appendingPathComponent("secret.txt"); try bytes("secret").write(to: target)
        let pic = dir.appendingPathComponent(script.lastPathComponent + ".bible.images/bib-1.webp")
        try FileManager.default.removeItem(at: pic)
        try FileManager.default.createSymbolicLink(at: pic, withDestinationURL: target)
        let outcome = try #require(ElectronMigration.importIfNeeded(script: script, io: StoreIO(), timeZone: Self.utc))
        #expect(outcome.pictures == 0)
        #expect(!FileManager.default.fileExists(atPath: CompanionLayout(script: script).bibleFolder.appendingPathComponent("bib-1.webp").path))
    }

    @Test func anImportFailedOrKilledAtAnyStepNeverLeavesAHalfFolderAndTheOldFilesIntact() throws {
        let probeDir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: probeDir) }
        let probeScript = try Self.makeElectronScript(in: probeDir)
        let probe = StoreIO()
        _ = ElectronMigration.importIfNeeded(script: probeScript, io: probe, timeZone: Self.utc)
        let expected = Scratch.snapshot(CompanionLayout(script: probeScript).folder)
        let steps = probe.trace.count
        #expect(steps > 25 && !expected.isEmpty)
        var runs = 0
        for k in 0..<steps {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 3))] {
                let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
                let script = try Self.makeElectronScript(in: dir)
                let before = Scratch.snapshot(dir)
                let outcome = ElectronMigration.importIfNeeded(script: script, io: faults.io(), timeZone: Self.utc)
                runs += 1
                let label = Comment(rawValue: "\(faults.mode) at step \(k) (\(probe.trace[k]))")
                let folder = CompanionLayout(script: script).folder
                let final = FileManager.default.fileExists(atPath: folder.path)
                if final { #expect(Scratch.snapshot(folder) == expected, label) }   // there when complete
                if outcome?.wrote == true { #expect(final, label) }
                let after = Scratch.snapshot(dir)
                for (path, data) in before { #expect(after[path] == data, label) }
                // The retry (next open) completes the import when the folder is not there yet.
                if !final {
                    let retry = try #require(ElectronMigration.importIfNeeded(script: script, io: StoreIO(), timeZone: Self.utc), label)
                    #expect(retry.wrote && Scratch.snapshot(folder) == expected, label)
                }
            }
        }
        #expect(runs == steps * 3)
    }
}
