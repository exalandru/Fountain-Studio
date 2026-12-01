import Foundation
import FountainCore
import Testing
@testable import FountainStore

// Plan step 2, part B: the project folder on disk (FORMAT.md "Project folder (format 1)"), I-P5: every file
// old or new, every portrait / mood reference resolvable, a plain retry converges, no half folder.

private var fm: FileManager { FileManager.default }

enum ProjectSamples {
    static func bible(image: String?) -> BibleFile {
        BibleFile(entries: [BibleEntry(id: "bib-1", kind: .character, name: "ALICE", image: image, updatedAt: 5)])
    }

    /// One recognisable value per file; `tag` tells the old state from the new one.
    static func set(tag: String, portrait: String, mood: String) -> ProjectSet {
        var set = ProjectSet()
        set.manifest = ManifestFile(name: "The Last Signal", brief: ProjectBrief(logline: tag, moodImages: [mood]))
        set.bible = bible(image: portrait)
        set.world = WorldFile(rules: [WorldRule(id: "r1", text: tag)])
        set.canon = CanonFile(facts: [CanonFact(id: "c1", sheet: "bib-1", field: "fact", text: tag)])
        set.ideas = IdeasFile(cards: [IdeaCard(id: "i1", kind: .idea, text: tag, sheets: ["bib-1"])])
        return set
    }

    static func layout(_ dir: URL) -> ProjectLayout { ProjectLayout(root: dir, folderName: "The Last Signal.fountainproject") }

    static let oldPortrait = "bib-1.png", newPortrait = "bib-1.webp"
    static let oldMood = "mood-a.png", newMood = "mood-b.webp"

    static func old() -> ProjectSet { set(tag: "old", portrait: oldPortrait, mood: oldMood) }
    static func new() -> ProjectSet { set(tag: "new", portrait: newPortrait, mood: newMood) }

    static func seedOld(_ layout: ProjectLayout) throws -> ProjectSet {
        var c = ProjectFileChanges()
        c.writes = [("bible/" + oldPortrait, Data([1])), ("moods/" + oldMood, Data([2]))]
        return try ProjectStore.write(old(), dirty: .all, changes: c, to: layout, io: StoreIO())
    }

    static func newChanges() -> ProjectFileChanges {
        var c = ProjectFileChanges()
        c.writes = [("bible/" + newPortrait, Data([3])), ("moods/" + newMood, Data([4]))]
        c.removals = ["bible/" + oldPortrait, "moods/" + oldMood]
        return c
    }
}

@Suite struct ProjectStoreTests {
    static func scratch() throws -> (URL, ProjectLayout) {
        let dir = try Scratch.directory()
        return (dir, ProjectSamples.layout(dir))
    }

    @Test func layoutNamesEveryPart() {
        let layout = ProjectLayout(root: URL(fileURLWithPath: "/tmp/films"), folderName: "X.fountainproject")
        let base = "/tmp/films/X.fountainproject"
        #expect(layout.folder.path == base)
        #expect(layout.manifestFile.path == base + "/manifest.json" && layout.bibleFile.path == base + "/bible.json")
        #expect(layout.bibleFolder.path == base + "/bible" && layout.moodsFolder.path == base + "/moods")
        #expect(layout.worldFile.path == base + "/world.json" && layout.canonFile.path == base + "/canon.json")
        #expect(layout.ideasFile.path == base + "/ideas.json")
        #expect(ProjectFileKind.allCases.map { layout.url(of: $0).lastPathComponent } == ProjectFileKind.allCases.map(\.rawValue))
    }

    @Test func aDefaultProjectCreatesNothing() throws {
        let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
        let io = StoreIO()
        let written = try ProjectStore.write(ProjectSet(), dirty: .all, to: layout, io: io)
        #expect(!fm.fileExists(atPath: layout.folder.path) && io.trace.isEmpty && written == ProjectSet())
        let loaded = ProjectStore.load(layout)
        #expect(loaded.set == ProjectSet() && loaded.fingerprint == ProjectFingerprint())
    }

    @Test func writeThenLoadRoundTripsInTheDocumentedOrder() throws {
        let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
        let set = ProjectSamples.old()
        var changes = ProjectFileChanges()
        changes.writes = [("bible/bib-1.png", Data([1])), ("moods/mood-a.png", Data([2]))]
        let io = StoreIO()
        try ProjectStore.write(set, dirty: .all, changes: changes, to: layout, io: io)
        let renames = io.trace.filter { $0.hasPrefix("rename") }.map { String($0.dropFirst(7)) }
        #expect(renames == ["bib-1.png", "mood-a.png", "bible.json", "world.json", "canon.json", "ideas.json", "manifest.json"])
        let (loaded, fp) = ProjectStore.load(layout)
        var expected = set
        expected.health = Dictionary(uniqueKeysWithValues: ProjectFileKind.allCases.map { ($0, CompanionHealth.ok) })
        #expect(loaded == expected)
        #expect(fp.manifest != nil && fp.bible != nil && fp.world != nil && fp.canon != nil && fp.ideas != nil)
        // Deterministic bytes: writing what was loaded changes nothing.
        let before = Scratch.snapshot(layout.folder)
        try ProjectStore.write(loaded, dirty: .all, to: layout, io: StoreIO())
        #expect(Scratch.snapshot(layout.folder) == before)
    }

    @Test func onlyWhatIsDirtyIsWritten() throws {
        let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
        let io = StoreIO()
        try ProjectStore.write(ProjectSamples.old(), dirty: [.world, .ideas], to: layout, io: io)
        #expect(try Set(fm.contentsOfDirectory(atPath: layout.folder.path)) == ["world.json", "ideas.json"])
        #expect(io.trace.filter { $0.hasPrefix("rename") } == ["rename world.json", "rename ideas.json"])
    }

    @Test func unknownFieldsOfTheCurrentFormatSurviveAWrite() throws {
        let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try bytes(#"{"format":1,"name":"N","futureRoot":{"a":[1,2]}}"#).write(to: layout.manifestFile)
        try bytes(#"{"format":1,"rules":[],"events":[],"futureWorld":3}"#).write(to: layout.worldFile)
        var (set, _) = ProjectStore.load(layout)
        set.manifest.name = "M"
        try ProjectStore.write(set, dirty: [.manifest, .world], to: layout, io: StoreIO())
        let manifest = try String(contentsOf: layout.manifestFile, encoding: .utf8)
        let world = try String(contentsOf: layout.worldFile, encoding: .utf8)
        #expect(manifest.contains("futureRoot") && manifest.contains("\"M\"") && world.contains("futureWorld"))
    }

    @Test func aNewerFileMakesTheWholeProjectReadOnly() throws {
        for newer in ProjectFileKind.allCases {
            let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
            _ = try ProjectSamples.seedOld(layout)
            let theirs = bytes(newer == .bible ? #"{"format":2,"entries":[],"x":1}"# : #"{"format":2,"x":1}"#)
            try theirs.write(to: layout.url(of: newer))
            let before = Scratch.snapshot(layout.folder)
            var (set, _) = ProjectStore.load(layout)
            #expect(set.newerFormat == 2 && set.isReadOnly && set.health(newer) == .newer(2), "\(newer)")
            set.world = WorldFile(rules: [WorldRule(id: "z", text: "z")])
            var c = ProjectFileChanges(); c.writes = [("bible/x.png", Data([9]))]
            #expect(throws: ProjectStoreError.readOnly(format: 2), "\(newer)") { try ProjectStore.write(set, dirty: .all, changes: c, to: layout, io: StoreIO()) }
            #expect(Scratch.snapshot(layout.folder) == before, "\(newer): nothing written")
        }
    }

    @Test func aDamagedFileIsKeptOnceBeforeItIsReplaced() throws {
        let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try bytes("{ not json").write(to: layout.canonFile)
        var (set, _) = ProjectStore.load(layout)
        #expect(set.health(.canon) == .damaged(.unreadable) && set.canon == CanonFile())
        set.canon = CanonFile(facts: [CanonFact(id: "c1", sheet: "s", field: "fact", text: "t")])
        set = try ProjectStore.write(set, dirty: .canon, to: layout, io: StoreIO())
        let kept = layout.folder.appendingPathComponent("canon.json.damaged")
        #expect(try Data(contentsOf: kept) == bytes("{ not json") && set.health(.canon) == .ok)
        try bytes("{ other garbage").write(to: layout.canonFile)
        var again = ProjectStore.load(layout).set
        again.canon = CanonFile(facts: [CanonFact(id: "c2", sheet: "s", field: "fact", text: "u")])
        try ProjectStore.write(again, dirty: .canon, to: layout, io: StoreIO())
        #expect(try Data(contentsOf: kept) == bytes("{ not json"), "the forensic copy is kept once")
    }

    @Test func pathsAndImageSizesAreChecked() throws {
        let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
        let bad = ["../x.png", "bible/../x", "/etc/passwd", "bible/a/b", "other/a.png", "bible/.hidden", "bible/", "moods/a.png", "moods/mood-.png",
            "moods/mood-a.gif", "moods/mood-../a.png", "versions/a.png", "x"]
        for path in bad {
            var c = ProjectFileChanges(); c.writes = [(path, Data([1]))]
            #expect(throws: ProjectStoreError.invalidPath(path)) { try ProjectStore.write(ProjectSet(), dirty: [], changes: c, to: layout, io: StoreIO()) }
            var r = ProjectFileChanges(); r.removals = [path]
            #expect(throws: ProjectStoreError.invalidPath(path)) { try ProjectStore.write(ProjectSet(), dirty: [], changes: r, to: layout, io: StoreIO()) }
        }
        var big = ProjectFileChanges(); big.writes = [("moods/mood-a.png", Data(count: ProjectStore.maxImageBytes + 1))]
        #expect(throws: ProjectStoreError.imageTooLarge(name: "moods/mood-a.png", bytes: ProjectStore.maxImageBytes + 1)) {
            try ProjectStore.write(ProjectSet(), dirty: [], changes: big, to: layout, io: StoreIO())
        }
        var ok = ProjectFileChanges(); ok.writes = [("moods/mood-a_1-b.heic", Data([1])), ("bible/bib-1.webp", Data([1]))]
        try ProjectStore.write(ProjectSet(), dirty: [], changes: ok, to: layout, io: StoreIO())
        #expect(try fm.contentsOfDirectory(atPath: layout.moodsFolder.path) == ["mood-a_1-b.heic"])
    }

    @Test func oldTemporariesAreSweptByTheNextWriteAndRecentOnesStay() throws {
        let (dir, layout) = try Self.scratch(); defer { try? fm.removeItem(at: dir) }
        try? AtomicFile.write(bytes("x"), to: layout.worldFile, io: Faults(.kill(3)).io())
        try? AtomicFile.write(bytes("x"), to: layout.bibleFolder.appendingPathComponent("a.png"), io: Faults(.kill(3)).io())
        func temps() -> Int {
            [layout.folder, layout.bibleFolder].reduce(0) { $0 + ((try? fm.contentsOfDirectory(atPath: $1.path)) ?? []).filter(AtomicFile.isTemporary).count }
        }
        #expect(temps() == 2)
        var set = ProjectSet(); set.world = WorldFile(rules: [WorldRule(id: "r", text: "t")])
        try ProjectStore.write(set, dirty: .world, to: layout, io: StoreIO())
        #expect(temps() == 2, "a recent temporary may be a write in progress")
        try ProjectStore.write(set, dirty: .world, to: layout, io: StoreIO(), now: Date().addingTimeInterval(120))
        #expect(temps() == 0)
    }

    // MARK: Fault injection over a full project write

    /// Every JSON file is the old or the new one; every reference resolves.
    static func assertConsistent(_ layout: ProjectLayout, _ label: String) {
        let (set, _) = ProjectStore.load(layout)
        let old = ProjectSamples.old(), new = ProjectSamples.new()
        for file in ProjectFileKind.allCases { #expect(set.health(file) == .ok, "\(label): \(file) is \(set.health(file))") }
        #expect(set.manifest == old.manifest || set.manifest == new.manifest, "\(label): manifest is neither state")
        #expect(set.bible == old.bible || set.bible == new.bible, "\(label): bible is neither state")
        #expect(set.world == old.world || set.world == new.world, "\(label): world is neither state")
        #expect(set.canon == old.canon || set.canon == new.canon, "\(label): canon is neither state")
        #expect(set.ideas == old.ideas || set.ideas == new.ideas, "\(label): ideas is neither state")
        for entry in set.bible.entries { if let image = entry.image {
            #expect(fm.fileExists(atPath: layout.bibleFolder.appendingPathComponent(image).path), "\(label): portrait \(image) missing") } }
        for mood in set.manifest.brief.moodImages {
            #expect(fm.fileExists(atPath: layout.moodsFolder.appendingPathComponent(mood).path), "\(label): mood \(mood) missing")
        }
    }

    @Test func aWriteKilledOrFailedAtAnyStepNeverLeavesAnInconsistentProject() throws {
        let probeDir = try Scratch.directory(); defer { try? fm.removeItem(at: probeDir) }
        let probeLayout = ProjectSamples.layout(probeDir)
        _ = try ProjectSamples.seedOld(probeLayout)
        let probe = StoreIO()
        try ProjectStore.write(ProjectSamples.new(), dirty: .all, changes: ProjectSamples.newChanges(), to: probeLayout, io: probe)
        let steps = probe.trace.count
        #expect(steps > 30)
        var runs = 0
        for k in 0..<steps {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 1))] {
                let dir = try Scratch.directory(); defer { try? fm.removeItem(at: dir) }
                let layout = ProjectSamples.layout(dir)
                _ = try ProjectSamples.seedOld(layout)
                do { try ProjectStore.write(ProjectSamples.new(), dirty: .all, changes: ProjectSamples.newChanges(), to: layout, io: faults.io()) } catch {}
                runs += 1
                Self.assertConsistent(layout, "\(faults.mode) at step \(k) (\(probe.trace[k]))")
                // A plain retry converges on the new state and the old plain files are gone.
                try ProjectStore.write(ProjectSamples.new(), dirty: .all, changes: ProjectSamples.newChanges(), to: layout, io: StoreIO())
                var expected = ProjectSamples.new()
                expected.health = Dictionary(uniqueKeysWithValues: ProjectFileKind.allCases.map { ($0, CompanionHealth.ok) })
                #expect(ProjectStore.load(layout).set == expected, "retry after step \(k)")
                Self.assertConsistent(layout, "after retry \(k)")
                #expect(!fm.fileExists(atPath: layout.bibleFolder.appendingPathComponent(ProjectSamples.oldPortrait).path))
                #expect(!fm.fileExists(atPath: layout.moodsFolder.appendingPathComponent(ProjectSamples.oldMood).path))
            }
        }
        #expect(runs == steps * 3)
    }

    @Test func aFirstWriteOfANewProjectNeverPublishesAReferenceBeforeItsFile() throws {
        // From nothing: at every step each JSON on disk that names a portrait or mood has that file beside it.
        let probeDir = try Scratch.directory(); defer { try? fm.removeItem(at: probeDir) }
        var c = ProjectFileChanges(); c.writes = [("bible/" + ProjectSamples.newPortrait, Data([3])), ("moods/" + ProjectSamples.newMood, Data([4]))]
        let probe = StoreIO()
        try ProjectStore.write(ProjectSamples.new(), dirty: .all, changes: c, to: ProjectSamples.layout(probeDir), io: probe)
        for k in 0..<probe.trace.count {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 1))] {
                let dir = try Scratch.directory(); defer { try? fm.removeItem(at: dir) }
                let layout = ProjectSamples.layout(dir)
                do { try ProjectStore.write(ProjectSamples.new(), dirty: .all, changes: c, to: layout, io: faults.io()) } catch {}
                let (set, _) = ProjectStore.load(layout)
                for file in ProjectFileKind.allCases { #expect([.ok, .absent].contains(set.health(file)), "step \(k): \(file) \(set.health(file))") }
                for entry in set.bible.entries { if let image = entry.image {
                    #expect(fm.fileExists(atPath: layout.bibleFolder.appendingPathComponent(image).path), "step \(k): portrait") } }
                for mood in set.manifest.brief.moodImages { #expect(fm.fileExists(atPath: layout.moodsFolder.appendingPathComponent(mood).path), "step \(k): mood") }
                try ProjectStore.write(ProjectSamples.new(), dirty: .all, changes: c, to: layout, io: StoreIO())
                #expect(ProjectStore.load(layout).set.manifest == ProjectSamples.new().manifest, "retry after \(k)")
            }
        }
    }
}

@Suite struct ProjectCreateTests {
    static func projectFolders(_ dir: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.lowercased().hasSuffix(".fountainproject") }
    }

    @Test func createsTheFolderWithItsManifest() throws {
        let dir = try Scratch.directory(); defer { try? fm.removeItem(at: dir) }
        let io = StoreIO()
        let layout = try ProjectStore.create(in: dir, name: "  The Last Signal ", io: io)
        #expect(layout.root == dir && layout.folderName == "The Last Signal.fountainproject")
        #expect(try fm.contentsOfDirectory(atPath: layout.folder.path) == ["manifest.json"])
        let loaded = ProjectStore.load(layout)
        #expect(loaded.set.health(.manifest) == .ok && loaded.set.manifest.name == "The Last Signal")
        #expect(loaded.set.manifest == ManifestFile(name: "The Last Signal"))
        #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["The Last Signal.fountainproject"], "no staging folder left")
        #expect(io.trace.contains("rename The Last Signal.fountainproject"))
    }

    @Test func refusesAFolderThatAlreadyHoldsAProjectAndInvalidNames() throws {
        let dir = try Scratch.directory(); defer { try? fm.removeItem(at: dir) }
        for name in ["", "   ", "\n\t", "a/b", ".hidden", String(repeating: "n", count: 250), "x\0y"] {
            #expect(throws: ProjectStoreError.invalidName(name), "\(name.debugDescription)") { try ProjectStore.create(in: dir, name: name, io: StoreIO()) }
        }
        #expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
        try ProjectStore.create(in: dir, name: "One", io: StoreIO())
        let before = Scratch.snapshot(dir)
        #expect(throws: ProjectStoreError.projectExists("One.fountainproject")) { try ProjectStore.create(in: dir, name: "Two", io: StoreIO()) }
        #expect(throws: ProjectStoreError.projectExists("One.fountainproject")) { try ProjectStore.create(in: dir, name: "One", io: StoreIO()) }
        try fm.createDirectory(at: dir.appendingPathComponent("other/Z.FOUNTAINPROJECT"), withIntermediateDirectories: true)
        #expect(throws: ProjectStoreError.projectExists("Z.FOUNTAINPROJECT")) { try ProjectStore.create(in: dir.appendingPathComponent("other"), name: "Two", io: StoreIO()) }
        #expect(Scratch.snapshot(dir).filter { $0.key.hasPrefix("/One") } == before)
    }

    @Test func aCreateKilledOrFailedAtAnyStepLeavesNoHalfFolderAndARetryConverges() throws {
        let probeDir = try Scratch.directory(); defer { try? fm.removeItem(at: probeDir) }
        let probe = StoreIO()
        try ProjectStore.create(in: probeDir, name: "P", io: probe)
        let steps = probe.trace.count
        #expect(steps >= 6)
        for k in 0..<steps {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 1))] {
                let dir = try Scratch.directory(); defer { try? fm.removeItem(at: dir) }
                let label = "\(faults.mode) at step \(k) (\(probe.trace[k]))"
                do { try ProjectStore.create(in: dir, name: "P", io: faults.io()) } catch {}
                // Either the complete project, or no project folder at all (a hidden staging folder may stay).
                let found = Self.projectFolders(dir)
                if !found.isEmpty {
                    #expect(found == ["P.fountainproject"], "\(label)")
                    let loaded = ProjectStore.load(ProjectLayout(root: dir, folderName: "P.fountainproject"))
                    #expect(loaded.set.health(.manifest) == .ok && loaded.set.manifest.name == "P", "half project: \(label)")
                }
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !found.contains(name) {
                    #expect(name.hasPrefix(".") && name.hasSuffix(".creating"), "\(label): stray \(name)")
                }
                if case .failOnly = faults.mode, found.isEmpty { #expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty, "\(label): staging cleaned") }
                if found.isEmpty {
                    // A retry converges.
                    let layout = try ProjectStore.create(in: dir, name: "P", io: StoreIO())
                    #expect(ProjectStore.load(layout).set.manifest.name == "P", "retry after \(label)")
                } else {
                    // The project made it: a retry says so instead of making a second one.
                    #expect(throws: ProjectStoreError.projectExists("P.fountainproject")) { try ProjectStore.create(in: dir, name: "P", io: StoreIO()) }
                }
            }
        }
    }

    @Test func anOldStagingFolderIsSweptByTheNextCreate() throws {
        let dir = try Scratch.directory(); defer { try? fm.removeItem(at: dir) }
        _ = try? ProjectStore.create(in: dir, name: "P", io: Faults(.kill(3)).io())
        let stale = (try fm.contentsOfDirectory(atPath: dir.path)).filter { $0.hasSuffix(".creating") }
        #expect(stale.count == 1 && Self.projectFolders(dir).isEmpty)
        try ProjectStore.create(in: dir, name: "P", io: StoreIO())
        #expect(try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".creating") } == stale, "a recent staging may be a create in progress")
        try fm.removeItem(at: dir.appendingPathComponent("P.fountainproject"))
        try ProjectStore.create(in: dir, name: "P", io: StoreIO(), now: Date().addingTimeInterval(120))
        #expect(try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".creating") }.isEmpty)
    }
}
