import Foundation
import FountainCore
import Testing
@testable import FountainStore

// Plan step 2, part A: companion format 2. `project.json` -> `script.json`, lazily (FORMAT.md): opening never
// writes; the write that writes the script state writes `script.json` and removes `project.json` last.

@Suite struct ScriptCompanionTests {
    static func layout() throws -> (URL, CompanionLayout) {
        let dir = try Scratch.directory()
        return (dir, CompanionLayout(script: dir.appendingPathComponent("s.fountain")))
    }

    /// A script state with recognisable values.
    static func state(width: Int = 300, locked: String? = nil) -> ScriptFile {
        var file = ScriptFile()
        file.view.sidebar.width = width
        if let locked { file.revision.versionId = locked; file.revision.lockedAt = 7 }
        return file
    }

    /// The bytes a format 1 build wrote: the same schema with `format` 1.
    static func format1(_ file: ScriptFile) -> Data {
        let text = file.encoded().replacingOccurrences(of: "\"format\": 2", with: "\"format\": 1")
        precondition(text.contains("\"format\": 1"))
        return Data(text.utf8)
    }

    static func seedLegacy(_ layout: CompanionLayout, _ file: ScriptFile) throws {
        try FileManager.default.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try format1(file).write(to: layout.legacyProjectFile)
    }

    @Test func theLayoutNamesBothFiles() {
        let layout = CompanionLayout(script: URL(fileURLWithPath: "/tmp/x/A.fountain"))
        #expect(layout.scriptFile.path == "/tmp/x/A.fountainstudio/script.json")
        #expect(layout.legacyProjectFile.path == "/tmp/x/A.fountainstudio/project.json")
        #expect(layout.url(of: .script) == layout.scriptFile && CompanionFile.script.rawValue == "script.json")
    }

    @Test func aFormat1FolderReadsAsTheSameModelAndOpeningWritesNothing() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        let model = Self.state(width: 333, locked: "v1")
        try Self.seedLegacy(layout, model)
        let before = Scratch.snapshot(layout.folder)
        let loaded = CompanionStore.load(layout)
        #expect(loaded.set.project == model && loaded.set.health(.script) == .ok)
        #expect(loaded.fingerprint.script == nil && loaded.fingerprint.legacyScript != nil)
        #expect(Scratch.snapshot(layout.folder) == before, "load never writes")
        // A save that changes no companion (nothing dirty) writes nothing either, backup chain aside.
        let io = StoreIO()
        let script = layout.script
        try bytes("text").write(to: script)
        let result = try DocumentSaver.save(
            DocumentSaveRequest(script: script, newText: bytes("text"), backupCount: 0, set: loaded.set, dirty: []), io: io
        ) {}
        #expect(!result.companionsWritten)
        // The save housekeeping may try to remove a partial backup that does not exist; nothing is created or replaced.
        #expect(io.trace.allSatisfy { $0.hasPrefix("remove") }, "\(io.trace)")
        #expect(Scratch.snapshot(layout.folder) == before)
    }

    @Test func aCompanionChangeWritesScriptJsonAndRemovesProjectJson() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        try Self.seedLegacy(layout, Self.state(width: 333))
        var set = CompanionStore.load(layout).set
        set.project.view.sidebar.width = 350
        let io = StoreIO()
        let written = try CompanionStore.write(set, dirty: .project, to: layout, io: io)
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: layout.scriptFile.path) && !fm.fileExists(atPath: layout.legacyProjectFile.path))
        #expect(io.trace.filter { $0.hasPrefix("rename") } == ["rename script.json"])
        #expect(io.trace.last == "remove project.json", "the removal is the last step: \(io.trace)")
        let text = try String(contentsOf: layout.scriptFile, encoding: .utf8)
        #expect(text.contains("\"format\": 2"))
        let back = CompanionStore.load(layout)
        #expect(back.set.project == set.project && back.set.project.view.sidebar.width == 350 && written.health(.script) == .ok)
        // Nothing else was touched: no bible, no versions.
        #expect(try fm.contentsOfDirectory(atPath: layout.folder.path) == ["script.json"])
    }

    @Test func aWriteOfOtherFilesLeavesProjectJsonAlone() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        try Self.seedLegacy(layout, Self.state(width: 333))
        var set = CompanionStore.load(layout).set
        set.bible = sampleBible()
        try CompanionStore.write(set, dirty: .bible, to: layout, io: StoreIO())
        #expect(FileManager.default.fileExists(atPath: layout.legacyProjectFile.path))
        #expect(!FileManager.default.fileExists(atPath: layout.scriptFile.path), "the rename waits for the script state to change")
        #expect(CompanionStore.load(layout).set.project.view.sidebar.width == 333)
    }

    @Test func bothFilesPresentScriptJsonWinsAndTheNextWriteRemovesProjectJson() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        try Self.seedLegacy(layout, Self.state(width: 111))
        try Data(Self.state(width: 222).encoded().utf8).write(to: layout.scriptFile)
        var set = CompanionStore.load(layout).set
        #expect(set.project.view.sidebar.width == 222 && set.health(.script) == .ok)
        set.project.view.sidebar.width = 223
        try CompanionStore.write(set, dirty: .project, to: layout, io: StoreIO())
        #expect(!FileManager.default.fileExists(atPath: layout.legacyProjectFile.path))
        #expect(CompanionStore.load(layout).set.project.view.sidebar.width == 223)
    }

    @Test func aNewerMajorOfProjectJsonIsReadOnlyAndNeverTouched() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try bytes(#"{"format":3,"view":{"sidebar":{"width":999}},"newThing":[1]}"#).write(to: layout.legacyProjectFile)
        let before = Scratch.snapshot(layout.folder)
        var set = CompanionStore.load(layout).set
        #expect(set.health(.script) == .newer(3) && set.isReadOnly)
        set.project.view.sidebar.width = 300
        #expect(throws: CompanionStoreError.readOnly(format: 3)) { try CompanionStore.write(set, dirty: .all, to: layout, io: StoreIO()) }
        #expect(Scratch.snapshot(layout.folder) == before)
        // Beside a `script.json` a newer `project.json` still holds the folder read-only: it is never removed unseen.
        try Data(Self.state().encoded().utf8).write(to: layout.scriptFile)
        let both = CompanionStore.load(layout).set
        #expect(both.health(.script) == .newer(3))
        #expect(throws: CompanionStoreError.readOnly(format: 3)) { try CompanionStore.write(both, dirty: .project, to: layout, io: StoreIO()) }
        #expect(FileManager.default.fileExists(atPath: layout.legacyProjectFile.path))
    }

    @Test func aDamagedProjectJsonIsKeptOnceThenReplacedByScriptJson() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try bytes("{ not json").write(to: layout.legacyProjectFile)
        var set = CompanionStore.load(layout).set
        #expect(set.health(.script) == .damaged(.unreadable))
        set.project.view.sidebar.width = 301
        try CompanionStore.write(set, dirty: .project, to: layout, io: StoreIO())
        #expect(try Data(contentsOf: layout.folder.appendingPathComponent("project.json.damaged")) == bytes("{ not json"))
        #expect(FileManager.default.fileExists(atPath: layout.scriptFile.path) && !FileManager.default.fileExists(atPath: layout.legacyProjectFile.path))
    }

    @Test func aFormat1VersionsIndexReadsAndIsWrittenAsFormat2() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: layout.versionsFolder, withIntermediateDirectories: true)
        let index = VersionsIndex(versions: [sampleVersion("a")])
        let v1 = index.encoded().replacingOccurrences(of: "\"format\": 2", with: "\"format\": 1")
        #expect(v1.contains("\"format\": 1"))
        try Data(v1.utf8).write(to: layout.versionsIndexFile)
        var set = CompanionStore.load(layout).set
        #expect(set.versions == index && set.health(.versionsIndex) == .ok)
        set.versions = VersionsIndex(versions: [sampleVersion("a"), sampleVersion("b", date: 1_780_000_000_000)])
        try CompanionStore.write(set, dirty: .versions, to: layout, io: StoreIO())
        #expect(try String(contentsOf: layout.versionsIndexFile, encoding: .utf8).contains("\"format\": 2"))
    }

    @Test func theFingerprintSeesAnExternalEditOfEitherName() throws {
        let (dir, layout) = try Self.layout(); defer { try? FileManager.default.removeItem(at: dir) }
        try Self.seedLegacy(layout, Self.state(width: 111))
        let first = CompanionStore.fingerprint(layout)
        try Self.format1(Self.state(width: 112)).write(to: layout.legacyProjectFile)
        let second = CompanionStore.fingerprint(layout)
        #expect(second != first)
        try Data(Self.state(width: 113).encoded().utf8).write(to: layout.scriptFile)
        let third = CompanionStore.fingerprint(layout)
        #expect(third != second && third.script != nil)
        try FileManager.default.removeItem(at: layout.scriptFile)
        #expect(CompanionStore.fingerprint(layout) == second)
    }

    // MARK: Fault injection over the upgrade

    /// Old: `project.json` (format 1) locked on v1, with a version and a portrait. New: the lock moved to v2 and
    /// the script state changed, so the one write carries the rename.
    static func seedOld(_ layout: CompanionLayout) throws -> CompanionSet {
        var set = CompanionSet()
        set.versions = VersionsIndex(versions: [sampleVersion("v1")])
        set.bible = sampleBible(image: "bib-1.png")
        set.project = state(width: 300, locked: "v1")
        var c = CompanionFileChanges()
        c.writes = [("versions/" + sampleVersion("v1").file, bytes("v1 text")), ("bible/bib-1.png", Data([1]))]
        try CompanionStore.write(set, dirty: [.versions, .bible], changes: c, to: layout, io: StoreIO())
        try format1(set.project).write(to: layout.legacyProjectFile)
        return set
    }

    @Test func theUpgradeWriteKilledOrFailedAtAnyStepLeavesTheOldPairOrTheNewFile() throws {
        let probeDir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: probeDir) }
        let probeLayout = CompanionLayout(script: probeDir.appendingPathComponent("s.fountain"))
        let old = try Self.seedOld(probeLayout)
        var new = old
        new.project = Self.state(width: 410, locked: "v2")
        new.versions = VersionsIndex(versions: [sampleVersion("v2", date: 1_780_000_000_000)])
        var changes = CompanionFileChanges()
        changes.writes = [("versions/" + sampleVersion("v2").file, bytes("v2 text"))]
        changes.removals = ["versions/" + sampleVersion("v1").file]
        let probe = StoreIO()
        try CompanionStore.write(new, dirty: .all, changes: changes, to: probeLayout, io: probe)
        let steps = probe.trace.count
        #expect(probe.trace.last == "remove project.json")
        #expect(steps > 12)
        var runs = 0
        for k in 0..<steps {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 1))] {
                let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
                let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
                _ = try Self.seedOld(layout)
                do { try CompanionStore.write(new, dirty: .all, changes: changes, to: layout, io: faults.io()) } catch {}
                runs += 1
                let label = "\(faults.mode) at step \(k) (\(probe.trace[k]))"
                let fm = FileManager.default
                let hasScript = fm.fileExists(atPath: layout.scriptFile.path)
                let hasLegacy = fm.fileExists(atPath: layout.legacyProjectFile.path)
                #expect(hasScript || hasLegacy, "\(label): neither script.json nor project.json")
                let (set, _) = CompanionStore.load(layout)
                for f in CompanionFile.allCases { #expect(set.health(f) == .ok, "\(label): \(f) is \(set.health(f))") }
                #expect(set.project == old.project || set.project == new.project, "\(label): script state is neither state")
                // The script state that is read is the one the lock refers to: the version it points at exists.
                if let id = set.project.revision.versionId {
                    let v = set.versions.versions.first { $0.id == id }
                    #expect(v != nil && fm.fileExists(atPath: layout.versionsFolder.appendingPathComponent(v?.file ?? "-").path), "\(label): dangling lock \(id)")
                }
                // A plain retry converges: one file, the new state.
                try CompanionStore.write(new, dirty: .all, changes: changes, to: layout, io: StoreIO())
                let final = CompanionStore.load(layout).set
                #expect(final.project == new.project && final.versions == new.versions, "retry after \(label)")
                #expect(fm.fileExists(atPath: layout.scriptFile.path) && !fm.fileExists(atPath: layout.legacyProjectFile.path), "retry after \(label)")
            }
        }
        #expect(runs == steps * 3)
    }
}
