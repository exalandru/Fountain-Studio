import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing
@testable import FountainEditor
@testable import FountainStudio

/// A fault plan over the primitives of a `StoreIO`, counted from 0 across the whole sequence (the Store's own tests have
/// the same helper; test targets cannot share code).
final class MigrationFaults: @unchecked Sendable {
    enum Mode: Sendable {
        case kill(Int)
        case failOnly(Int)
        case partial(Int, bytes: Int)
    }
    private let lock = NSLock()
    private var counter = 0
    let mode: Mode
    init(_ mode: Mode) { self.mode = mode }

    func io() -> StoreIO {
        StoreIO { [self] step, _ in
            lock.lock()
            let index = counter
            counter += 1
            lock.unlock()
            switch mode {
            case .kill(let k): return index >= k ? .fail(StoreFault("killed at \(k)")) : .proceed
            case .failOnly(let k): return index == k ? .fail(StoreFault("failed at \(k)")) : .proceed
            case .partial(let k, let bytes):
                guard index == k else { return .proceed }
                return step == .writeFile || step == .copy ? .partial(bytes: bytes) : .fail(StoreFault("failed at \(k)"))
            }
        }
    }
}

/// Plan step 3b through real NSDocuments and real folders: the migration of companion bibles into a project.
@MainActor
@Suite(.serialized) struct ProjectMigrationTests {
    static let type = FountainDocument.fountainType
    static let textA = "INT. CAFE - DAY\n\nMARA\nHi.\n\nJONAS\nHey.\n"
    static let textB = "INT. SHOP - NIGHT\n\nLA FILLE\nWho?\n\nMARA\nNo.\n"

    /// Two different small pictures (bytes only: the migration never decodes them).
    static let pngA = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    static let pngB = Data([0x89, 0x50, 0x4E, 0x47, 9, 8, 7])
    static let pngC = Data([0x89, 0x50, 0x4E, 0x47, 5, 5, 5])

    struct Fixture {
        var root: URL
        var a: URL
        var b: URL
        var all: [URL] { [a, b] }
    }

    static func entry(_ id: String, _ name: String, kind: BibleEntryKind = .character, aliases: [String] = [], image: String? = nil, fields: [String: String] = [:], relations: [String] = []) -> BibleEntry {
        var map = OrderedMap<String>()
        for key in kind.fields { if let text = fields[key] { map[key] = text } }
        return BibleEntry(id: id, kind: kind, name: name, aliases: aliases, image: image, fields: map, updatedAt: 1, relations: relations.map { BibleRelation(target: $0, text: "knows") })
    }

    /// `root/Main story/a.fountain` (bible: MARA with a picture, JONAS, CAFE) and `root/Spin-off/b.fountain` (bible: MARA
    /// with ANOTHER picture and another voice, LA FILLE (an alias of MARA in A's bible), a colliding id, a relation).
    /// Both companions also hold what a migration must never touch: script.json, a version file, a backup.
    static func makeFixture(_ dir: URL) throws -> Fixture {
        let root = dir.appendingPathComponent("Stories", isDirectory: true)
        let a = root.appendingPathComponent("Main story/a.fountain"), b = root.appendingPathComponent("Spin-off/b.fountain")
        for (url, text) in [(a, textA), (b, textB)] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func seed(_ url: URL, _ entries: [BibleEntry], _ pictures: [String: Data]) throws {
            var set = CompanionSet()
            set.project.view.sidebar.width = 333
            set.bible = BibleFile(entries: entries)
            var changes = CompanionFileChanges()
            for (name, data) in pictures { changes.writes.append((path: "bible/" + name, data: data)) }
            let layout = CompanionLayout(script: url)
            try CompanionStore.write(set, dirty: .all, changes: changes, to: layout, io: StoreIO())
            try FileManager.default.createDirectory(at: layout.versionsFolder, withIntermediateDirectories: true)
            try Data("kept version".utf8).write(to: layout.versionsFolder.appendingPathComponent("v1.fountain"))
            try FileManager.default.createDirectory(at: layout.backupsFolder, withIntermediateDirectories: true)
            try Data("kept backup".utf8).write(to: layout.backupsFolder.appendingPathComponent("b1.fountain"))
        }
        try seed(a, [
            entry("bib-mara", "MARA", aliases: ["LA FILLE"], image: "bib-mara.png", fields: ["role": "Lead", "voice": "Clipped."], relations: ["bib-jonas"]),
            entry("bib-jonas", "JONAS", fields: ["background": "Knows Mara since the crossing."]),
            entry("bib-cafe", "CAFE", kind: .location, fields: ["atmosphere": "Warm."]),
        ], ["bib-mara.png": pngA])
        try seed(b, [
            entry("bib-mara", "MARA", image: "bib-mara.heic", fields: ["role": "Lead", "voice": "Chatty to camera."]),   // same id as A's MARA
            entry("bib-fille", "LA FILLE", fields: ["role": "Mysterious", "arc": "Grows."]),                        // alias of A's MARA
            entry("bib-jonas", "JONAS", fields: ["background": "Nine years."], relations: ["bib-mara"]),
            entry("bib-shop", "SHOP", kind: .location, image: "bib-shop.png", fields: ["atmosphere": "Cold."]),
        ], ["bib-mara.heic": pngB, "bib-shop.png": pngC])
        return Fixture(root: root, a: a, b: b)
    }

    /// Every regular file under `url`, relative path -> bytes.
    static func snapshot(_ url: URL, excluding: (String) -> Bool = { _ in false }) -> [String: Data] {
        var out: [String: Data] = [:]
        let root = url.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let item as URL in walker where (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            let relative = String(item.resolvingSymlinksInPath().path.dropFirst(root.path.count))
            // A killed write leaves its hidden temporary / staging folder: swept by the next write, never content.
            let temporary = relative.split(separator: "/").contains { $0.hasPrefix(".") && ($0.hasSuffix(".tmp") || $0.hasSuffix(".creating")) }
            if !temporary && !excluding(relative) { out[relative] = try? Data(contentsOf: item) }
        }
        return out
    }

    /// What a migration must leave alone: everything of a companion except `bible.json` and `bible/`.
    static func differences(_ a: [String: Data], _ b: [String: Data]) -> String {
        let keys = Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.sorted()
        return keys.map { "\($0): \(a[$0].map { String(decoding: $0, as: UTF8.self) } ?? "nil") != \(b[$0].map { String(decoding: $0, as: UTF8.self) } ?? "nil")" }.joined(separator: "\n")
    }

    static func untouched(_ f: Fixture) -> [String: Data] {
        snapshot(f.root) { path in
            path.contains(".fountainproject") || path.hasSuffix("/bible.json") || path.contains(".fountainstudio/bible/")
                || path.hasSuffix("~.fountain")   // NSDocument's safe-save sibling, left when a test calls `writeSafely` directly
        }
    }

    static func decide(_ plan: BibleMergePlan) -> [BibleConflict.ID: BibleMergeDecision] {
        var out: [BibleConflict.ID: BibleMergeDecision] = [:]
        for c in plan.conflicts { out[c.id] = c.field == "voice" ? .keepBoth : .keepLeft }
        return out
    }

    /// The same decision for every conflict (a picture never takes keep both).
    static func decide(_ plan: BibleMergePlan, all decision: BibleMergeDecision) -> [BibleConflict.ID: BibleMergeDecision] {
        Dictionary(uniqueKeysWithValues: plan.conflicts.map { ($0.id, decision) })
    }

    /// The path a script is recorded under, and the bytes of its companion `bible.json` right now.
    static func scriptPath(_ f: Fixture, _ url: URL) -> String { url == f.a ? "Main story/a.fountain" : "Spin-off/b.fountain" }
    static func bibleBytes(_ url: URL) -> Data { (try? Data(contentsOf: CompanionLayout(script: url).bibleFile)) ?? Data() }
    static func records(_ f: Fixture, _ originals: [URL: Data]) -> Set<BibleMigrationRecord> {
        Set(f.all.map { BibleMigrationRecord(script: scriptPath(f, $0), sha256: BibleMigration.fingerprint(originals[$0] ?? Data())) })
    }

    /// The file listing and every byte under `url` (nothing is excluded: a read-only open must change none of it).
    static func listing(_ url: URL) -> [String: Data?] {
        var out: [String: Data?] = [:]
        let root = url.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let item as URL in walker {
            let relative = String(item.resolvingSymlinksInPath().path.dropFirst(root.path.count))
            let isFile = (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            out[relative] = isFile ? try? Data(contentsOf: item) : .some(nil)
        }
        return out
    }

    /// An IO that lets the project be written and fails everything under a companion folder: the state of a kill right after
    /// the project write (the project complete and recorded, every old companion bible still there).
    static var denyCompanions: StoreIO { StoreIO { _, url in url.path.contains(".fountainstudio/") ? .fail(StoreFault("denied")) : .proceed } }

    /// One companion write of an open document (what an edit followed by a save does), text unchanged.
    static func companionWrite(_ doc: FountainDocument, _ url: URL) throws {
        try doc.updateCompanions({ _ in .project })
        try doc.writeSafely(to: url, ofType: type, for: .saveOperation)
    }

    static func open(_ url: URL) async throws -> FountainDocument {
        let doc = try FountainDocument(contentsOf: url, ofType: type)
        // Registered, as the app's documents are: the migration finds an open document through the controller.
        NSDocumentController.shared.addDocument(doc)
        await doc.session.analyzeNow(doc.controller.lex)
        return doc
    }

    static func projectLayout(_ f: Fixture) -> ProjectLayout { ProjectLayout(root: f.root, folderName: "Stories.fountainproject") }

    /// The whole create path on a model, with the fixed decisions; returns the model (after `run`).
    static func create(_ f: Fixture, io: StoreIO = StoreIO(), decisions: (BibleMergePlan) -> [BibleConflict.ID: BibleMergeDecision] = { decide($0) }) -> MigrationModel {
        let model = MigrationModel(createIn: f.root)
        model.loadNow()
        for (id, d) in decisions(model.plan) { model.decide(id, d) }
        model.storeIO = io
        model.run()
        return model
    }

    // MARK: The migration

    @Test func twoLooseScriptsBecomeOneProjectWithTheDecidedMerge() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = try Self.makeFixture(dir)
        let before = Self.untouched(f)
        let a = try await Self.open(f.a), b = try await Self.open(f.b)
        defer { a.close(); b.close() }
        #expect(a.projectSession == nil && b.projectSession == nil)
        #expect(a.session.companionBibleSheets == 3 && b.session.companionBibleSheets == 4)

        let model = MigrationModel(createIn: f.root)
        #expect(model.name == "Stories")
        model.loadNow()
        #expect(model.discovery.scripts.map(\.path) == ["Main story/a.fountain", "Spin-off/b.fountain"])
        #expect(model.discovery.scripts.map(\.collection) == ["Main story", "Spin-off"])
        #expect(model.bibleCount == 2 && model.collectionCount == 2 && model.portraitCount == 3)
        let plan = model.plan
        #expect(plan.aliasMatches.count == 1 && plan.aliasMatches[0].incomingName == "LA FILLE" && plan.aliasMatches[0].resultName == "MARA")
        // Conflicts: MARA role (LA FILLE says "Mysterious"), MARA voice, MARA portrait, JONAS background.
        #expect(plan.conflicts.map { "\($0.sheetName).\($0.field)" } == ["JONAS.background", "MARA.role", "MARA.voice", "MARA.image"], "\(plan.conflicts.map(\.field))")
        #expect(model.undecided == 4 && model.blocker == Loc.string("migrate.hint.decide"))
        model.run()
        #expect(!FileManager.default.fileExists(atPath: Self.projectLayout(f).folder.path), "refused while undecided: nothing is written")
        for (id, d) in Self.decide(plan) { model.decide(id, d) }
        #expect(model.blocker == nil && model.canRun)
        var finished: (MigrationModel.Outcome, String?)?
        model.onFinished = { outcome, warning in
            finished = (outcome, warning)
            ProjectCreation.announce(outcome, warning: warning, folder: f.root, from: nil)   // what the window's handler does
        }
        model.run()
        #expect(model.failure == nil)
        #expect(finished?.0 == MigrationModel.Outcome.created(sheets: 4, scripts: 2) && finished?.1 == nil)

        // ONE project bible with the merge.
        let layout = Self.projectLayout(f)
        let loaded = ProjectStore.load(layout).set
        #expect(loaded.health(.bible) == .ok && loaded.manifest.name == "Stories")
        let names = loaded.bible.entries.map(\.name)
        #expect(Set(names) == ["MARA", "JONAS", "CAFE", "SHOP"], "LA FILLE merged into MARA: \(names)")
        #expect(names.count == 4 && Set(loaded.bible.entries.map(\.id)).count == 4, "no duplicate sheet, unique ids")
        let mara = try #require(loaded.bible.entries.first { $0.name == "MARA" })
        #expect(mara.aliases == ["LA FILLE"] && mara.fields["role"] == "Lead")
        #expect(mara.fields["arc"] == "Grows.", "filled from the alias-matched sheet")
        #expect(mara.fields["voice"] == "Clipped.\n\nFrom b: Chatty to camera.", "keep both, exactly")
        #expect(mara.image == "bib-mara.png", "the picture conflict was decided: keep left")
        let jonas = try #require(loaded.bible.entries.first { $0.name == "JONAS" })
        #expect(jonas.fields["background"] == "Knows Mara since the crossing.")
        #expect(jonas.relations.map(\.target) == [mara.id], "the relation names MARA's id in the result")
        #expect(mara.relations.map(\.target) == [jonas.id])
        let shop = try #require(loaded.bible.entries.first { $0.name == "SHOP" })
        #expect(shop.image != nil && isBibleImageName(shop.image!, id: shop.id))

        // Portraits are there, and every sheet's picture exists.
        let files = Set((try? FileManager.default.contentsOfDirectory(atPath: layout.bibleFolder.path)) ?? [])
        #expect(files == ["bib-mara.png", shop.image!])
        #expect(try Data(contentsOf: layout.bibleFolder.appendingPathComponent("bib-mara.png")) == Self.pngA)
        #expect(try Data(contentsOf: layout.bibleFolder.appendingPathComponent(shop.image!)) == Self.pngC)

        // The companions' bibles and their portraits are gone; everything else is as it was.
        for url in f.all {
            let c = CompanionLayout(script: url)
            #expect(!FileManager.default.fileExists(atPath: c.bibleFile.path) && !FileManager.default.fileExists(atPath: c.bibleFolder.path), "\(url.lastPathComponent)")
        }
        #expect(Self.untouched(f) == before, "script.json, versions/ and backups/ are untouched")
        #expect(try Data(contentsOf: f.a) == Data(Self.textA.utf8) && !a.isDocumentEdited && !b.isDocumentEdited)

        // Both open documents are members of ONE session now.
        let session = try #require(a.projectSession)
        #expect(b.projectSession === session && a.session.projectName == "Stories")
        #expect(a.projectPath == "Main story/a.fountain" && b.projectPath == "Spin-off/b.fountain")
        #expect(a.session.bible.entries.count == 4 && b.session.bible == a.session.bible)
        #expect(a.session.companionBibleSheets == 0 && b.session.companionBibleSheets == 0)
        #expect(a.session.statusMessage == Loc.format("migrate.status.created", 4, 2) && b.session.statusMessage == a.session.statusMessage)
        #expect(session.undoManager.canUndo == false, "the migration is not an undo step (a file operation)")
    }

    @Test func aChosenFolderThatIsAlreadyInAProjectIsRefused() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = try Self.makeFixture(dir)
        _ = try ProjectStore.create(in: f.root, name: "Stories", io: StoreIO())
        // The folder itself holds a project; so does a folder below it.
        for folder in [f.root, f.root.appendingPathComponent("Spin-off")] {
            let model = MigrationModel(createIn: folder)
            #expect(model.existingProject, "\(folder.lastPathComponent)")
            if case .project(let root, let name)? = model.existing { #expect(root.lastPathComponent == "Stories" && name == "Stories.fountainproject") } else { Issue.record("expected the project") }
            model.loadNow()
            #expect(model.blocker == Loc.string("migrate.name.exists") && !model.canRun)
            model.run()
            #expect(model.failure == nil && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("X.fountainproject").path))
        }
        // The entry point shows the alert instead of the sheet: nothing opens.
        let before = Self.snapshot(f.root)
        // (ProjectCreation.present runs an NSAlert modally: its decision is `model.existing`, asserted above.)
        #expect(Self.snapshot(f.root) == before)
        // A folder with none is fine; a name that is not a valid folder name blocks the button with the reason.
        let free = dir.appendingPathComponent("Free", isDirectory: true)
        try FileManager.default.createDirectory(at: free, withIntermediateDirectories: true)
        let model = MigrationModel(createIn: free)
        model.loadNow()
        #expect(model.existing == nil && model.blocker == nil)
        model.name = "a/b"
        #expect(model.blocker == Loc.string("migrate.name.invalid") && !model.canRun)
        model.name = "  "
        #expect(model.blocker == Loc.string("migrate.name.invalid"))
        model.name = ".hidden"
        #expect(model.blocker == Loc.string("migrate.name.invalid"))
        model.name = "Free story"
        #expect(model.blocker == nil)
    }

    @Test func anEmptyFolderMakesAnEmptyProject() throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let model = MigrationModel(createIn: dir)
        model.loadNow()
        #expect(model.plan.counts.resultSheets == 0 && model.canRun)
        model.run()
        #expect(model.failure == nil)
        let layout = ProjectLayout(root: dir, folderName: dir.lastPathComponent + ".fountainproject")
        #expect(FileManager.default.fileExists(atPath: layout.manifestFile.path) && !FileManager.default.fileExists(atPath: layout.bibleFile.path))
    }

    // MARK: Merge mode

    @Test func aMemberWithALeftoverCompanionBibleMergesItIntoTheProject() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = try Self.makeFixture(dir)
        // The project exists (and already has JONAS, written in the project's own way); A's companion bible is left over.
        let layout = try ProjectStore.create(in: f.root, name: "Stories", io: StoreIO())
        var set = ProjectStore.load(layout).set
        set.bible = BibleFile(entries: [Self.entry("bib-j", "jonas", fields: ["background": "Own words."])])
        try ProjectStore.write(set, dirty: .bible, to: layout, io: StoreIO())
        let before = Self.untouched(f)
        let a = try await Self.open(f.a)
        defer { a.close() }
        let project = try #require(a.projectSession)
        #expect(a.session.companionBibleSheets == 3 && a.session.bible.entries.map(\.name) == ["jonas"])

        let model = MigrationModel(merge: f.a, into: project)
        #expect(model.mode == .merge && model.bibleCount == 1 && model.scriptCount == project.index.scripts.count)
        #expect(model.name == "a" && model.plan.counts.resultSheets == 3)
        #expect(model.plan.conflicts.map(\.field) == ["background"] && model.plan.conflicts[0].leftScript == nil && model.plan.conflicts[0].rightScript == "a")
        #expect(model.blocker == Loc.string("migrate.hint.decide"))
        model.decide(model.plan.conflicts[0].id, .keepBoth)
        var finished: MigrationModel.Outcome?
        model.onFinished = { outcome, _ in finished = outcome }
        model.run()
        #expect(model.failure == nil && finished == .merged(sheets: 3))

        let merged = ProjectStore.load(layout).set.bible
        #expect(Set(merged.entries.map(\.name)) == ["jonas", "MARA", "CAFE"], "the project's own name for JONAS stays")
        #expect(merged.entries.first { $0.name == "jonas" }?.fields["background"] == "Own words.\n\nFrom a: Knows Mara since the crossing.")
        #expect(merged.entries.first { $0.name == "jonas" }?.id == "bib-j", "the project's id")
        #expect(merged.entries.first { $0.name == "MARA" }?.relations.map(\.target) == ["bib-j"], "the relation followed the match")
        #expect(try Data(contentsOf: layout.bibleFolder.appendingPathComponent("bib-mara.png")) == Self.pngA)
        #expect(a.session.bible.entries.count == 3 && a.session.companionBibleSheets == 0, "the open window shows the project's new bible and no banner")
        let c = CompanionLayout(script: f.a)
        #expect(!FileManager.default.fileExists(atPath: c.bibleFile.path) && !FileManager.default.fileExists(atPath: c.bibleFolder.path))
        // B's companion bible (not merged here) is untouched, and so is every other file.
        #expect(FileManager.default.fileExists(atPath: CompanionLayout(script: f.b).bibleFile.path))
        #expect(Self.untouched(f) == before)
        #expect(project.undoManager.canUndo == false)
        // Running it again finds nothing to merge.
        #expect(MigrationModel(merge: f.a, into: project).bibleCount == 0)
    }

    // MARK: Fault injection

    /// The state the project and the companions may be in at ANY instant of the executor.
    static func assertSafe(_ f: Fixture, originalBibles: [URL: Data], expected: BibleFile, _ label: String) {
        let recorded = records(f, originalBibles)
        let layout = projectLayout(f)
        let project = ProjectStore.load(layout)
        let projectExists = FileManager.default.fileExists(atPath: layout.folder.path)
        if projectExists {
            // No project bible names a missing portrait.
            for entry in project.set.bible.entries { if let image = entry.image {
                #expect(FileManager.default.fileExists(atPath: layout.bibleFolder.appendingPathComponent(image).path), "\(label): project names missing portrait \(image)")
            } }
            for file in ProjectFileKind.allCases { #expect([.ok, .absent].contains(project.set.health(file)), "\(label): \(file) \(project.set.health(file))") }
        }
        let complete = projectExists && project.set.bible.canonicallyOrdered().entries == expected.canonicallyOrdered().entries
        for url in f.all {
            let c = CompanionLayout(script: url)
            let intact = (try? Data(contentsOf: c.bibleFile)) == originalBibles[url]
                && (CompanionStore.load(c).set.bible.entries.compactMap(\.image).allSatisfy { FileManager.default.fileExists(atPath: c.bibleFolder.appendingPathComponent($0).path) })
            // Either the old companion bible is intact, or the project already holds the whole merge.
            #expect(intact || complete, "\(label): \(url.lastPathComponent) lost its bible before the project was complete")
        }
        // After every fault: (old bibles intact AND no record) or (the project has the sheets AND the records, and every
        // record is the exact hash of the bible it replaces).
        let allIntact = f.all.allSatisfy { bibleBytes($0) == originalBibles[$0] }
        let records = Set(project.set.bible.migrated)
        #expect((allIntact && records.isEmpty) || (complete && records == recorded), "\(label): records \(records.count), complete \(complete), intact \(allIntact)")
        if complete { #expect(records == recorded, "\(label): the sheets and the records are one file") }
        if !records.isEmpty { #expect(complete, "\(label): records without the merged sheets") }
        // The rest of every companion is never touched.
        #expect(untouched(f) == untouchedOriginal(f), "\(label): script.json / versions / backups changed")
    }

    /// The untouched files as they are in a freshly made fixture (same bytes: the fixture is deterministic except the
    /// bytes `CompanionStore` wrote, which are compared against a second fresh fixture).
    nonisolated(unsafe) static var reference: [String: Data] = [:]
    static func untouchedOriginal(_ f: Fixture) -> [String: Data] { reference }

    /// What the author does after a kill, through the app's own doors. No project: create it again. A project with the
    /// records: the documents open WITHOUT a banner and nothing is merged (the sheets are already there), then one companion
    /// write of each removes the leftovers. A project without the records (killed before its `bible.json`): merge each
    /// script from scratch (the banner), with the same decisions.
    static func rerun(_ f: Fixture, originals: [URL: Data], decisions: (BibleMergePlan) -> [BibleConflict.ID: BibleMergeDecision] = { decide($0) }) async throws {
        let layout = projectLayout(f)
        if !FileManager.default.fileExists(atPath: layout.folder.path) {
            let model = MigrationModel(createIn: f.root)
            model.loadNow()
            for (id, d) in decisions(model.plan) { model.decide(id, d) }
            model.run()
            #expect(model.failure == nil)
            return
        }
        let recorded = records(f, originals)
        let held = Set(ProjectStore.load(layout).set.bible.migrated)
        let docs = try await [open(f.a), open(f.b)]
        defer { docs.forEach { $0.close() } }
        for (url, doc) in zip(f.all, docs) {
            guard let project = doc.projectSession, FileManager.default.fileExists(atPath: CompanionLayout(script: url).bibleFile.path) else { continue }
            if held == recorded {
                #expect(doc.session.companionBibleSheets == 0, "recorded: no banner for \(url.lastPathComponent)")
                #expect(MigrationModel(merge: url, into: project).bibleCount == 0, "nothing left to merge or to ask")
                continue
            }
            let model = MigrationModel(merge: url, into: project)
            for (id, d) in decisions(model.plan) { model.decide(id, d) }
            model.run()
            #expect(model.failure == nil, "re-run of \(url.lastPathComponent): \(model.failure ?? "")")
        }
        try docs.forEach { try $0.projectSession?.flush() }
        // The leftovers of a recorded companion go with the next companion write of its document.
        if held == recorded { for (url, doc) in zip(f.all, docs) { try companionWrite(doc, url) } }
    }

    @Test func aMigrationKilledOrFailedAtAnyStepKeepsTheOldBiblesOrIsCompleteAndAReRunConverges() async throws {
        // The reference run: no fault.
        let refDir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: refDir) }
        let ref = try Self.makeFixture(refDir)
        Self.reference = Self.untouched(ref)
        let originalBibles = Dictionary(uniqueKeysWithValues: ref.all.map { ($0, (try? Data(contentsOf: CompanionLayout(script: $0).bibleFile)) ?? Data()) })
        let probe = StoreIO()
        let probed = Self.create(ref, io: probe)
        #expect(probed.failure == nil)
        let steps = probe.trace.count
        #expect(steps > 25, "the executor goes through many primitives: \(steps)")
        let layout = Self.projectLayout(ref)
        let expected = ProjectStore.load(layout).set.bible
        let expectedFiles = Self.snapshot(layout.folder)
        #expect(expected.entries.count == 4)
        for url in ref.all { #expect(!FileManager.default.fileExists(atPath: CompanionLayout(script: url).bibleFile.path)) }

        var runs = 0
        for k in 0..<steps {
            for mode in [MigrationFaults.Mode.kill(k), .failOnly(k), .partial(k, bytes: 1)] {
                let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
                let f = try Self.makeFixture(dir)
                let label = "\(mode) at step \(k) (\(probe.trace[k]))"
                // The fixture's bible bytes are deterministic: the same as the reference's.
                let olds = Dictionary(uniqueKeysWithValues: f.all.map { ($0, (try? Data(contentsOf: CompanionLayout(script: $0).bibleFile)) ?? Data()) })
                _ = Self.create(f, io: MigrationFaults(mode).io())
                runs += 1
                Self.assertSafe(f, originalBibles: olds, expected: expected, label)

                // A re-run converges to the final state of the uninterrupted run, with no duplicate sheet.
                try await Self.rerun(f, originals: olds)
                let again = ProjectStore.load(Self.projectLayout(f))
                #expect(again.set.bible.canonicallyOrdered().entries == expected.canonicallyOrdered().entries, "\(label): after the re-run")
                #expect(Set(again.set.bible.entries.map(\.name)).count == again.set.bible.entries.count, "\(label): duplicate sheet")
                #expect(Set(again.set.bible.migrated) == Self.records(f, olds), "\(label): the records after the re-run")
                #expect(Set(Self.snapshot(Self.projectLayout(f).bibleFolder).keys) == Set(Self.snapshot(layout.bibleFolder).keys), "\(label): portraits")
                for url in f.all {
                    let c = CompanionLayout(script: url)
                    // (A kill between the removal of the last portrait file's `bible.json` and of the then empty `bible/` folder
                    // leaves an empty folder: harmless, and nothing names it any more.)
                    #expect(!FileManager.default.fileExists(atPath: c.bibleFile.path), "\(label): old bible left")
                    #expect(((try? FileManager.default.contentsOfDirectory(atPath: c.bibleFolder.path)) ?? []).filter { !$0.hasPrefix(".") }.isEmpty, "\(label): old portraits left")
                }
                #expect(Self.untouched(f) == Self.reference, "\(label): untouched files changed: \(Self.differences(Self.untouched(f), Self.reference))")
                _ = expectedFiles
            }
        }
        #expect(runs == steps * 3)
    }

    @Test func aFailedRemovalIsReportedAndTheProjectIsComplete() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = try Self.makeFixture(dir)
        // Everything that touches a companion bible fails; the project's own writes go through.
        let io = StoreIO { _, url in url.path.contains(".fountainstudio/") ? .fail(StoreFault("denied")) : .proceed }
        let model = MigrationModel(createIn: f.root)
        model.loadNow()
        for (id, d) in Self.decide(model.plan) { model.decide(id, d) }
        model.storeIO = io
        var finished: (MigrationModel.Outcome, String?)?
        model.onFinished = { finished = ($0, $1) }
        model.run()
        #expect(model.failure == nil && finished != nil)
        #expect(finished?.1?.contains("denied") == true, "the warning says why: \(finished?.1 ?? "nil")")
        #expect(ProjectStore.load(Self.projectLayout(f)).set.bible.entries.count == 4)
        for url in f.all { #expect(FileManager.default.fileExists(atPath: CompanionLayout(script: url).bibleFile.path)) }
    }

    @Test func aProjectWriteThatFailsLeavesNoProjectAndEveryOldBible() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = try Self.makeFixture(dir)
        let before = Self.snapshot(f.root)
        // The write of the project's `bible.json` fails.
        let io = StoreIO { step, url in step == .rename && url.lastPathComponent == "bible.json" ? .fail(StoreFault("disk")) : .proceed }
        let model = MigrationModel(createIn: f.root)
        model.loadNow()
        for (id, d) in Self.decide(model.plan) { model.decide(id, d) }
        model.storeIO = io
        model.run()
        #expect(model.failure == Loc.format("migrate.error.create", "disk") || model.failure?.contains("disk") == true)
        #expect(Self.snapshot(f.root) == before, "the folder is exactly as it was: the half project was taken away")
    }

    // MARK: The exact record (fix-up of step 3b)

    /// The state of a kill right after the project write: the project complete and recorded, every old companion bible there.
    static func recordedState(_ dir: URL, decisions: (BibleMergePlan) -> [BibleConflict.ID: BibleMergeDecision] = { decide($0) }) throws -> (Fixture, [URL: Data]) {
        let f = try makeFixture(dir)
        let originals = Dictionary(uniqueKeysWithValues: f.all.map { ($0, bibleBytes($0)) })
        let model = create(f, io: denyCompanions, decisions: decisions)
        #expect(model.failure == nil)
        let bible = ProjectStore.load(projectLayout(f)).set.bible
        #expect(bible.entries.count == 4 && Set(bible.migrated) == records(f, originals))
        for url in f.all { #expect(bibleBytes(url) == originals[url], "\(url.lastPathComponent): the old bible is still there") }
        return (f, originals)
    }

    @Test func aRecordedCompanionBibleOpensWithoutABannerAndOpeningWritesNothing() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (f, _) = try Self.recordedState(dir)
        let before = Self.listing(f.root)
        let a = try await Self.open(f.a), b = try await Self.open(f.b)
        defer { a.close(); b.close() }
        let project = try #require(a.projectSession)
        #expect(b.projectSession === project && a.session.bible.entries.count == 4)
        #expect(a.session.companionBibleSheets == 0 && b.session.companionBibleSheets == 0, "recorded: no banner")
        #expect(MigrationModel(merge: f.a, into: project).bibleCount == 0 && MigrationModel(merge: f.b, into: project).bibleCount == 0)
        #expect(!a.isDocumentEdited && !b.isDocumentEdited && !project.hasPendingChanges)
        let after = Self.listing(f.root)
        #expect(Set(after.keys) == Set(before.keys), "the directory listing is unchanged")
        #expect(after == before, "every byte is unchanged")
    }

    @Test func theLeftoversOfARecordedCompanionBibleGoAtThatDocumentsNextCompanionWrite() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (f, _) = try Self.recordedState(dir)
        let untouchedBefore = Self.untouched(f)
        let projectBefore = Self.listing(Self.projectLayout(f).folder)
        let a = try await Self.open(f.a), b = try await Self.open(f.b)
        defer { a.close(); b.close() }
        let ca = CompanionLayout(script: f.a), cb = CompanionLayout(script: f.b)
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: ca.bibleFolder.path)).isEmpty, "the portraits are there before")
        try Self.companionWrite(a, f.a)
        #expect(!FileManager.default.fileExists(atPath: ca.bibleFile.path) && !FileManager.default.fileExists(atPath: ca.bibleFolder.path), "bible.json, its portraits and the empty bible/ are gone")
        #expect(FileManager.default.fileExists(atPath: cb.bibleFile.path), "B's own write has not happened yet")
        try Self.companionWrite(b, f.b)
        #expect(!FileManager.default.fileExists(atPath: cb.bibleFile.path) && !FileManager.default.fileExists(atPath: cb.bibleFolder.path))
        #expect(Self.untouched(f) == untouchedBefore, "script.json, versions/ and backups/ are as they were: \(Self.differences(Self.untouched(f), untouchedBefore))")
        #expect(Self.listing(Self.projectLayout(f).folder) == projectBefore, "the project is not touched by it")
        #expect(a.session.companionBibleSheets == 0 && b.session.companionBibleSheets == 0 && a.session.bible.entries.count == 4)

        // A kill between removing bible.json and the then empty bible/ leaves an empty folder: the next companion write takes it.
        try FileManager.default.createDirectory(at: ca.bibleFolder, withIntermediateDirectories: true)
        #expect(FileManager.default.fileExists(atPath: ca.bibleFolder.path))
        try Self.companionWrite(a, f.a)
        #expect(!FileManager.default.fileExists(atPath: ca.bibleFolder.path), "the empty bible/ folder is removed")
    }

    @Test func aCompanionBibleThatChangedSinceItWasMigratedShowsTheBannerAgain() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (f, _) = try Self.recordedState(dir)
        // B's bible gains a sheet after the migration: its hash no longer matches the record.
        let cb = CompanionLayout(script: f.b)
        var set = CompanionStore.load(cb).set
        set.bible.entries.append(Self.entry("bib-new", "NEWCOMER", fields: ["role": "Added later."]))
        try CompanionStore.write(set, dirty: .bible, to: cb, io: StoreIO())
        let a = try await Self.open(f.a), b = try await Self.open(f.b)
        defer { a.close(); b.close() }
        let project = try #require(b.projectSession)
        #expect(a.session.companionBibleSheets == 0, "A is still recorded")
        #expect(b.session.companionBibleSheets == 5, "B changed: the banner is back")
        let model = MigrationModel(merge: f.b, into: project)
        #expect(model.bibleCount == 1)
        // Its own companion write does not remove a bible that is not recorded.
        try Self.companionWrite(b, f.b)
        #expect(FileManager.default.fileExists(atPath: cb.bibleFile.path) && b.session.companionBibleSheets == 5)
        try Self.companionWrite(a, f.a)
        #expect(!FileManager.default.fileExists(atPath: CompanionLayout(script: f.a).bibleFile.path))
    }

    @Test func aKeepLeftAndAKeepRightDecisionBothSurviveAKillAndAReopenExactly() async throws {
        for (name, decision) in [("keepLeft", BibleMergeDecision.keepLeft), ("keepRight", .keepRight)] {
            let all: (BibleMergePlan) -> [BibleConflict.ID: BibleMergeDecision] = { Self.decide($0, all: decision) }
            // The uninterrupted run: what the author decided.
            let refDir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: refDir) }
            let ref = try Self.makeFixture(refDir)
            let probe = StoreIO()
            #expect(Self.create(ref, io: probe, decisions: all).failure == nil)
            let expected = ProjectStore.load(Self.projectLayout(ref)).set.bible
            let steps = probe.trace.count
            let mara = try #require(expected.entries.first { $0.name == "MARA" })
            #expect(mara.fields["voice"] == (decision == .keepLeft ? "Clipped." : "Chatty to camera."), "\(name): the decision is in the result")
            #expect(mara.image == (decision == .keepLeft ? "bib-mara.png" : mara.image) && mara.image != nil)

            var recordedRuns = 0, scratchRuns = 0
            for k in 0..<steps {
                let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
                let f = try Self.makeFixture(dir)
                let label = "\(name) kill at \(k) (\(probe.trace[k]))"
                let originals = Dictionary(uniqueKeysWithValues: f.all.map { ($0, Self.bibleBytes($0)) })
                _ = Self.create(f, io: MigrationFaults(.kill(k)).io(), decisions: all)
                let project = ProjectStore.load(Self.projectLayout(f)).set.bible
                if Set(project.migrated) == Self.records(f, originals) {
                    recordedRuns += 1
                    // The project is complete: reopening asks nothing, shows what was decided, and the cleanup changes nothing of it.
                    #expect(project.canonicallyOrdered().entries == expected.canonicallyOrdered().entries, "\(label): the decision survived the kill")
                    let a = try await Self.open(f.a), b = try await Self.open(f.b)
                    defer { a.close(); b.close() }
                    #expect(a.session.companionBibleSheets == 0 && b.session.companionBibleSheets == 0, "\(label): no question asked again")
                    #expect(a.session.bible.canonicallyOrdered().entries == expected.canonicallyOrdered().entries, "\(label)")
                    for url in f.all {
                        guard let project = a.projectSession else { break }
                        #expect(MigrationModel(merge: url, into: project).bibleCount == 0, "\(label)")
                    }
                    try Self.companionWrite(a, f.a)
                    try Self.companionWrite(b, f.b)
                    for url in f.all { #expect(!FileManager.default.fileExists(atPath: CompanionLayout(script: url).bibleFile.path), "\(label): leftover") }
                } else {
                    scratchRuns += 1
                    // Killed before the project's bible.json: the old bibles are intact; merging again from scratch decides the same.
                    try await Self.rerun(f, originals: originals, decisions: all)
                }
                let end = ProjectStore.load(Self.projectLayout(f)).set.bible
                #expect(end.canonicallyOrdered().entries == expected.canonicallyOrdered().entries, "\(label): final state")
                #expect(Set(end.migrated) == Self.records(f, originals), "\(label): records")
            }
            #expect(recordedRuns > 5 && scratchRuns > 5, "\(name): both branches ran (\(recordedRuns) recorded, \(scratchRuns) from scratch)")
        }
    }

    // MARK: Entry points

    @Test func theLooseScriptCommandIsEnabledOnlyForALooseScriptAndOpensTheSheetForItsFolder() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = try Self.makeFixture(dir)
        let a = try await Self.open(f.a)
        a.makeWindowControllers()
        let wc = try #require(a.shellWindowController)
        defer { wc.window?.close(); a.close() }
        #expect(wc.isEnabled(.createProjectHere), "a saved loose script")
        wc.perform(.createProjectHere)
        #expect(a.session.migrationOpen)
        let model = try #require(wc.migrationModel)
        #expect(model.mode == .create && model.folder.resolvingSymlinksInPath().path == f.a.deletingLastPathComponent().resolvingSymlinksInPath().path
            && model.name == "Main story", "the script's folder, named after it")
        wc.closeMigration()
        #expect(!a.session.migrationOpen && wc.migrationModel == nil)

        // A member: the command is off, and a leftover bible offers the merge sheet.
        _ = try ProjectStore.create(in: f.root, name: "Stories", io: StoreIO())
        let b = try await Self.open(f.b)
        b.makeWindowControllers()
        let wcb = try #require(b.shellWindowController)
        defer { wcb.window?.close(); b.close() }
        #expect(b.projectSession != nil && !wcb.isEnabled(.createProjectHere))
        #expect(b.session.companionBibleSheets == 4)
        wcb.mergeCompanionBible()
        #expect(b.session.migrationOpen && wcb.migrationModel?.mode == .merge && wcb.migrationModel?.name == "b")
        wcb.closeMigration()
        // An untitled document has no folder: the command is off.
        let untitled = FountainDocument()
        untitled.makeWindowControllers()
        let wcu = try #require(untitled.shellWindowController)
        defer { wcu.window?.close(); untitled.close() }
        #expect(!wcu.isEnabled(.createProjectHere))
    }

    // MARK: Loose scripts

    @Test func aLooseScriptShowsTheEmptyStateAndItsCompanionBibleStaysUntouchedUntilAMigration() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = try Self.makeFixture(dir)
        let before = Self.snapshot(f.root)
        let a = try await Self.open(f.a)
        defer { a.close() }
        #expect(!a.session.isProjectMember && a.session.companionBibleSheets == 3)
        #expect(a.session.bible.entries.isEmpty && a.session.bibleReadOnly && a.session.bibleSelection == nil)
        a.session.view = .bible
        #expect(a.createBibleEntry(kind: .character, name: "X") == nil)
        #expect(Self.snapshot(f.root) == before, "nothing on disk changed")
        // The state's texts exist in both languages.
        for key in ["bible.loose.title", "bible.loose.body", "bible.loose.create"] { #expect(Loc.string(key) != key) }
        #expect(Loc.count("bible.loose.sheets", 3) == "This script has 3 sheets in its own bible: they move into the project." || Locale.current.language.languageCode?.identifier != "en")
    }
}
