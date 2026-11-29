import Foundation
import FountainCore
import Testing
@testable import FountainStore

func sampleVersion(_ id: String, file: String? = nil, date: Double = 1_770_000_000_000) -> VersionEntry {
    VersionEntry(id: id, name: "V \(id)", date: date, file: file ?? "20260202-0340-v-\(id).fountain",
        stats: VersionStats(bytes: 10, lines: 2, scenes: 1))
}

func sampleBible(image: String? = nil) -> BibleFile {
    BibleFile(entries: [BibleEntry(id: "bib-1", kind: .character, name: "ALICE", image: image, updatedAt: 5)])
}

@Suite struct CompanionStoreTests {
    @Test func aPlainScriptCreatesNothing() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        let io = StoreIO()
        let written = try CompanionStore.write(CompanionSet(), dirty: .all, to: layout, io: io)
        #expect(!FileManager.default.fileExists(atPath: layout.folder.path), "default content must not create the folder")
        #expect(io.trace.isEmpty)
        #expect(written == CompanionSet())
        let loaded = CompanionStore.load(layout)
        #expect(loaded.set == CompanionSet() && loaded.fingerprint == CompanionFingerprint())
    }

    @Test func folderNameFollowsTheScript() {
        let layout = CompanionLayout(script: URL(fileURLWithPath: "/tmp/films/The Last Signal.fountain"))
        #expect(layout.folder.path == "/tmp/films/The Last Signal.fountainstudio")
    }

    @Test func writeThenLoadRoundTripsAndKeepsTheDocumentedOrder() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        var set = CompanionSet()
        set.project.revision.versionId = "snap-1"
        set.project.revision.lockedAt = 99
        set.project.view.sidebar.width = 300
        set.bible = sampleBible(image: "bib-1.png")
        set.versions = VersionsIndex(versions: [sampleVersion("snap-1")])
        var changes = CompanionFileChanges()
        changes.writes = [("versions/" + set.versions.versions[0].file, bytes("INT. A - DAY\n")), ("bible/bib-1.png", Data([0x89, 0x50]))]
        let io = StoreIO()
        try CompanionStore.write(set, dirty: .all, changes: changes, to: layout, io: io)
        let writes = io.trace.filter { $0.hasPrefix("rename") }.map { String($0.dropFirst(7)) }
        #expect(writes == ["20260202-0340-v-snap-1.fountain", "bib-1.png", "index.json", "bible.json", "project.json"])
        let (loaded, fp) = CompanionStore.load(layout)
        #expect(loaded.project == set.project && loaded.bible == set.bible && loaded.versions == set.versions)
        #expect(loaded.health.values.allSatisfy { $0 == .ok } && loaded.health.count == 3)
        #expect(fp.project != nil && fp.bible != nil && fp.versionsIndex != nil)
        // Deterministic bytes: a second write of the same model changes nothing.
        let before = Scratch.snapshot(layout.folder)
        try CompanionStore.write(loaded, dirty: .all, to: layout, io: StoreIO())
        #expect(Scratch.snapshot(layout.folder) == before)
    }

    @Test func onlyWhatIsDirtyIsWritten() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        var set = CompanionSet()
        set.project.view.sidebar.width = 333
        set.bible = sampleBible()
        let io = StoreIO()
        try CompanionStore.write(set, dirty: .project, to: layout, io: io)
        #expect(FileManager.default.fileExists(atPath: layout.projectFile.path))
        #expect(!FileManager.default.fileExists(atPath: layout.bibleFile.path))
        #expect(!FileManager.default.fileExists(atPath: layout.versionsFolder.path))
    }

    @Test func unknownFieldsOfTheCurrentFormatSurviveASave() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        try FileManager.default.createDirectory(at: layout.versionsFolder, withIntermediateDirectories: true)
        try bytes(#"{"format":1,"futureRoot":{"a":[1,2]},"view":{"sidebar":{"width":250,"futureSide":true},"futureView":"x"}}"#).write(to: layout.projectFile)
        try bytes(#"{"format":1,"entries":[{"id":"bib-1","kind":"character","name":"A","futureEntry":{"k":1}}],"futureBible":3}"#).write(to: layout.bibleFile)
        try bytes(#"{"format":1,"versions":[{"id":"s1","name":"n","date":5,"file":"a.fountain","futureVersion":"v"}],"futureIndex":null}"#).write(to: layout.versionsIndexFile)
        var (set, _) = CompanionStore.load(layout)
        set.project.view.sidebar.width = 260
        try CompanionStore.write(set, dirty: .all, to: layout, io: StoreIO())
        let project = try String(contentsOf: layout.projectFile, encoding: .utf8)
        let bible = try String(contentsOf: layout.bibleFile, encoding: .utf8)
        let index = try String(contentsOf: layout.versionsIndexFile, encoding: .utf8)
        for (text, needles) in [(project, ["futureRoot", "futureSide", "futureView", "260"]), (bible, ["futureEntry", "futureBible"]), (index, ["futureVersion", "futureIndex"])] {
            for n in needles { #expect(text.contains(n), "lost \(n)") }
        }
    }

    @Test func aNewerMajorIsRefusedAndNeverRewritten() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        try FileManager.default.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        let theirs = bytes(#"{"format":2,"view":{"sidebar":{"width":999}},"newThing":[1]}"#)
        try theirs.write(to: layout.projectFile)
        try bytes(#"{"format":1,"entries":[]}"#).write(to: layout.bibleFile)
        let before = Scratch.snapshot(layout.folder)
        var (set, _) = CompanionStore.load(layout)
        #expect(set.newerFormat == 2 && set.isReadOnly)
        #expect(set.health(.project) == .newer(2))
        set.bible = sampleBible()
        #expect(throws: CompanionStoreError.readOnly(format: 2)) { try CompanionStore.write(set, dirty: .all, to: layout, io: StoreIO()) }
        #expect(Scratch.snapshot(layout.folder) == before)
        // The save sequence writes neither companions nor backups, but still publishes the text.
        let script = layout.script
        try bytes("old").write(to: script)
        let io = StoreIO()
        var published = false
        let result = try DocumentSaver.save(DocumentSaveRequest(script: script, newText: bytes("new"), set: set, dirty: .all), io: io) {
            try bytes("new").write(to: script); published = true
        }
        #expect(published && !result.companionsWritten && io.trace.isEmpty)
        #expect(Scratch.snapshot(layout.folder) == before)
    }

    @Test func aDamagedFileIsKeptOnceBeforeItIsReplaced() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        try FileManager.default.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try bytes("{ not json").write(to: layout.projectFile)
        var (set, _) = CompanionStore.load(layout)
        #expect(set.health(.project) == .damaged(.unreadable))
        #expect(set.project == ProjectFile())
        set.project.view.sidebar.width = 301
        set = try CompanionStore.write(set, dirty: .project, to: layout, io: StoreIO())
        #expect(try Data(contentsOf: layout.folder.appendingPathComponent("project.json.damaged")) == bytes("{ not json"))
        #expect(set.health(.project) == .ok)
        // A later failure never overwrites the forensic copy.
        try bytes("{ other garbage").write(to: layout.projectFile)
        var again = CompanionStore.load(layout).set
        again.project.view.sidebar.width = 302
        try CompanionStore.write(again, dirty: .project, to: layout, io: StoreIO())
        #expect(try Data(contentsOf: layout.folder.appendingPathComponent("project.json.damaged")) == bytes("{ not json"))
    }

    @Test func aDamagedVersionsIndexIsNotOverwrittenHere() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        try FileManager.default.createDirectory(at: layout.versionsFolder, withIntermediateDirectories: true)
        try bytes(#"{"format":1}"#).write(to: layout.versionsIndexFile)
        var set = CompanionStore.load(layout).set
        #expect(set.health(.versionsIndex) == .damaged(.invalidSchema))
        set.versions = VersionsIndex(versions: [sampleVersion("a")])
        #expect(throws: CompanionStoreError.damagedVersionsIndex) { try CompanionStore.write(set, dirty: .versions, to: layout, io: StoreIO()) }
        #expect(try Data(contentsOf: layout.versionsIndexFile) == bytes(#"{"format":1}"#))
    }

    @Test func pathsAndImageSizesAreChecked() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        for bad in ["../x.fountain", "versions/../x", "/etc/passwd", "versions/a/b", "other/a.png", "versions/.hidden", "bible/"] {
            var c = CompanionFileChanges(); c.writes = [(bad, bytes("x"))]
            #expect(throws: CompanionStoreError.invalidPath(bad)) { try CompanionStore.write(CompanionSet(), dirty: [], changes: c, to: layout, io: StoreIO()) }
        }
        var big = CompanionFileChanges(); big.writes = [("bible/a.png", Data(count: CompanionStore.maxImageBytes + 1))]
        #expect(throws: CompanionStoreError.imageTooLarge(name: "bible/a.png", bytes: CompanionStore.maxImageBytes + 1)) {
            try CompanionStore.write(CompanionSet(), dirty: [], changes: big, to: layout, io: StoreIO())
        }
        #expect(!FileManager.default.fileExists(atPath: layout.folder.path))
    }

    // MARK: Fault injection over the companion set

    /// The old state on disk: a version v1, a portrait, project locked on v1.
    static func seed(_ layout: CompanionLayout) throws -> CompanionSet {
        var set = CompanionSet()
        set.versions = VersionsIndex(versions: [sampleVersion("v1")])
        set.bible = sampleBible(image: "bib-1.png")
        set.project.revision.versionId = "v1"
        set.project.revision.lockedAt = 1
        var c = CompanionFileChanges()
        c.writes = [("versions/" + set.versions.versions[0].file, bytes("v1 text")), ("bible/bib-1.png", Data([1]))]
        try CompanionStore.write(set, dirty: .all, changes: c, to: layout, io: StoreIO())
        return set
    }

    /// The new state: a second version, a second portrait, the lock moved to v2, v1 removed.
    static func next(from old: CompanionSet) -> (CompanionSet, CompanionFileChanges) {
        var set = old
        set.versions = VersionsIndex(versions: [sampleVersion("v2", date: 1_780_000_000_000)])
        set.bible = BibleFile(entries: [BibleEntry(id: "bib-1", kind: .character, name: "ALICE", image: "bib-1.webp", updatedAt: 6)])
        set.project.revision.versionId = "v2"
        set.project.revision.lockedAt = 2
        var c = CompanionFileChanges()
        c.writes = [("versions/" + sampleVersion("v2").file, bytes("v2 text")), ("bible/bib-1.webp", Data([2]))]
        c.removals = ["versions/" + sampleVersion("v1").file, "bible/bib-1.png"]
        return (set, c)
    }

    /// Every reference resolves, every JSON file is the old or the new one, never damaged.
    static func assertConsistent(_ layout: CompanionLayout, old: CompanionSet, new: CompanionSet, _ label: String) {
        let (set, _) = CompanionStore.load(layout)
        for f in CompanionFile.allCases { #expect(set.health(f) == .ok, "\(label): \(f) is \(set.health(f))") }
        #expect(set.project == old.project || set.project == new.project, "\(label): project is neither state")
        #expect(set.bible == old.bible || set.bible == new.bible, "\(label): bible is neither state")
        let unionIds = Set(old.versions.versions.map(\.id) + new.versions.versions.map(\.id))
        #expect(set.versions == old.versions || set.versions == new.versions || Set(set.versions.versions.map(\.id)) == unionIds, "\(label): versions is neither state")
        let fm = FileManager.default
        if let id = set.project.revision.versionId {
            let v = set.versions.versions.first { $0.id == id }
            #expect(v != nil, "\(label): the lock points at \(id), not in the index")
            if let v { #expect(fm.fileExists(atPath: layout.versionsFolder.appendingPathComponent(v.file).path), "\(label): version file of \(id) missing") }
        }
        for entry in set.bible.entries { if let image = entry.image {
            #expect(fm.fileExists(atPath: layout.bibleFolder.appendingPathComponent(image).path), "\(label): portrait \(image) missing") } }
        for v in set.versions.versions {
            #expect(fm.fileExists(atPath: layout.versionsFolder.appendingPathComponent(v.file).path), "\(label): listed version \(v.id) has no file")
        }
    }

    @Test func aSaveKilledOrFailedAtAnyStepNeverLeavesAnInconsistentCompanionSet() throws {
        // Learn the steps.
        let probeDir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: probeDir) }
        let probeLayout = CompanionLayout(script: probeDir.appendingPathComponent("s.fountain"))
        let old = try Self.seed(probeLayout)
        let (new, changes) = Self.next(from: old)
        let probe = StoreIO()
        try CompanionStore.write(new, dirty: .all, changes: changes, to: probeLayout, io: probe)
        let steps = probe.trace.count
        #expect(steps > 20)
        var runs = 0
        for k in 0..<steps {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 1))] {
                let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
                let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
                _ = try Self.seed(layout)
                let io = faults.io()
                do { try CompanionStore.write(new, dirty: .all, changes: changes, to: layout, io: io) } catch {}
                runs += 1
                Self.assertConsistent(layout, old: old, new: new, "\(faults.mode) at step \(k) (\(probe.trace[k]))")
                // The previous good state stays reachable until the new one fully replaces it, and a plain retry converges.
                try CompanionStore.write(new, dirty: .all, changes: changes, to: layout, io: StoreIO())
                let (final, _) = CompanionStore.load(layout)
                #expect(final.project == new.project && final.bible == new.bible && final.versions == new.versions, "retry after step \(k)")
                Self.assertConsistent(layout, old: new, new: new, "after retry \(k)")
                #expect(!FileManager.default.fileExists(atPath: layout.versionsFolder.appendingPathComponent(sampleVersion("v1").file).path))
            }
        }
        #expect(runs == steps * 3)
    }
}
