import AppKit
import CryptoKit
import FountainAppModel
import FountainCore
import FountainStore
import Observation

// Project creation and bible migration (plan step 3b). `BibleMigration` is the executor (the only code that moves a
// companion bible into a project; the Store does the I/O, in this order: (a) portraits and `bible.json` of the project,
// (b) only after (a) succeeded, each script's companion bible is removed). `MigrationModel` is the state of the sheet.

/// A script of the folder, as the sheet lists it.
struct FoundScript: Sendable, Equatable {
    var path: String
    var name: String
    var collection: String?
    var pages: Int
}

/// The companion bible of one script that waits for a migration.
struct MigrationSource: Sendable, Equatable {
    var scriptURL: URL
    /// Below the project root (or the chosen folder).
    var scriptPath: String
    var scriptName: String
    var bible: BibleFile
    /// File name -> fingerprint, for the portraits that are readable on disk.
    var fingerprints: [String: String]
    /// SHA-256 of the companion `bible.json`'s exact bytes as read for the plan: the migration record's hash.
    var sha256: String
    var hasSheets: Bool { !bible.entries.isEmpty }
}

struct MigrationDiscovery: Sendable, Equatable {
    var scripts: [FoundScript] = []
    /// Every script of the folder whose companion holds a bible file (sheets or not): all of them are removed.
    var sources: [MigrationSource] = []
}

enum MigrationError: Error, LocalizedError, Equatable {
    case missingPortrait(String)
    case undecided
    case merge(BibleMergeError)

    var errorDescription: String? {
        switch self {
        case .missingPortrait(let name): return name
        case .undecided: return Loc.string("migrate.hint.decide")
        case .merge(.overLimit): return Loc.format("migrate.overLimit", maxBibleEntries)
        case .merge: return Loc.string("migrate.hint.decide")
        }
    }
}

enum BibleMigration {
    /// SHA-256 of the bytes: two portraits are the same picture when it is equal.
    nonisolated static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The companion bible of `script`, when there is one a migration may take (a readable `bible.json` of a folder that is
    /// not read-only). Nil otherwise: a damaged file, a newer format, no bible, or a bible `recorded` says is already
    /// migrated (same path, same SHA-256 of its bytes: its leftovers are removed lazily, it is never merged again).
    nonisolated static func loadSource(script: URL, path: String, recorded: [BibleMigrationRecord] = []) -> MigrationSource? {
        let layout = CompanionLayout(script: script)
        guard FileManager.default.fileExists(atPath: layout.bibleFile.path) else { return nil }
        let (set, read) = CompanionStore.load(layout)
        guard set.health(.bible) == .ok, !set.isReadOnly, let bytes = read.bible else { return nil }
        let sha = fingerprint(bytes)
        if recorded.contains(BibleMigrationRecord(script: path, sha256: sha)) { return nil }
        var fingerprints: [String: String] = [:]
        for entry in set.bible.entries {
            guard let image = entry.image, isContainedFileName(image),
                let data = try? Data(contentsOf: layout.bibleFolder.appendingPathComponent(image)),
                data.count <= CompanionStore.maxImageBytes
            else { continue }
            fingerprints[image] = fingerprint(data)
        }
        return MigrationSource(
            scriptURL: script, scriptPath: path, scriptName: ProjectIndex.displayName(of: path), bible: set.bible,
            fingerprints: fingerprints, sha256: sha)
    }

    /// Lists a folder the way the project will see it: scripts (with their pages) and the companion bibles found.
    /// Heavy (it analyses every script): call it off the main actor.
    nonisolated static func discover(folder: URL) -> MigrationDiscovery {
        let built = ProjectIndexer.build(root: folder, membership: nil, live: [:], cache: ProjectIndexCache())
        var found = MigrationDiscovery()
        for script in built.index.scripts {
            found.scripts.append(FoundScript(path: script.path, name: script.name, collection: script.collection, pages: script.analysis.pageLabels.count))
        }
        for member in built.membership.members {
            let url = folder.appendingPathComponent(member.relativePath)
            if let source = loadSource(script: url, path: member.relativePath) { found.sources.append(source) }
        }
        return found
    }

    enum Target {
        /// A new project in `folder` named `name`.
        case create(folder: URL, name: String)
        /// The bible of an existing project, through its live session.
        case merge(ProjectSession)
    }

    struct Outcome {
        var layout: ProjectLayout
        /// Scripts whose companion bible could not be removed (the project holds the merge already: they show the
        /// banner and a re-run converges).
        var failedRemovals: [(script: URL, error: any Error)]
    }

    /// Runs the migration. Throws before anything is removed when step (a) fails; step (b) failures are reported in the
    /// outcome (the project is complete by then).
    ///
    /// Crash argument. (a) is `ProjectStore.create` (staged and renamed: no half project) and `ProjectStore.write`
    /// (portraits first, `bible.json` second: no sheet names a missing portrait at any instant). The `bible.json` it writes
    /// holds the merged sheets AND one record per migrated companion (script path, SHA-256 of that companion's bytes): one
    /// atomic file, so either neither or both exist. (b) starts only when (a) returned, and removes per script: portraits,
    /// `bible.json`, an empty `bible/`. A kill before the project's `bible.json` is renamed into place leaves every companion
    /// bible intact and no record: a re-run merges from scratch. A kill after leaves the project complete and recorded: a
    /// recorded companion bible is never merged again (no banner) and its leftovers go at that document's next companion write.
    @MainActor
    static func run(
        target: Target, merged mergedPlan: BibleMerged, sources: [MigrationSource], io: StoreIO,
        openDocument: @MainActor (URL) -> FountainDocument? = BibleMigration.openDocument
    ) throws -> Outcome {
        var merged = mergedPlan
        var records = merged.bible.migrated
        for source in sources {
            let record = BibleMigrationRecord(script: source.scriptPath, sha256: source.sha256)
            if !records.contains(record) { records.append(record) }
        }
        merged.bible.migrated = Array(records.suffix(maxBibleMigrated))
        var changes = ProjectFileChanges()
        for copy in merged.copies {
            guard let source = sources.first(where: { $0.scriptPath == copy.fromScript }) else {
                throw MigrationError.missingPortrait(copy.fromName)
            }
            let from = CompanionLayout(script: source.scriptURL).bibleFolder.appendingPathComponent(copy.fromName)
            guard let data = try? Data(contentsOf: from) else { throw MigrationError.missingPortrait(copy.fromName) }
            changes.writes.append((path: "bible/" + copy.toName, data: data))
        }
        changes.removals = merged.removals.map { "bible/" + $0 }

        // (a) the project.
        let layout: ProjectLayout
        switch target {
        case .create(let folder, let name):
            let created = try ProjectStore.create(in: folder, name: name, io: io)
            var set = ProjectStore.load(created).set
            set.bible = merged.bible
            do { try ProjectStore.write(set, dirty: .bible, changes: changes, to: created, io: io) } catch {
                // Only what this run created: the project was not there a moment ago.
                try? io.remove(created.folder)
                throw error
            }
            layout = created
        case .merge(let session):
            try session.applyMigration(merged.bible, writes: changes.writes, removals: changes.removals)
            layout = session.layout
        }

        // (b) the companions' bibles.
        var failed: [(URL, any Error)] = []
        for source in sources {
            do {
                if let document = openDocument(source.scriptURL) {
                    try document.removeCompanionBible(io: io)
                } else {
                    let layout = CompanionLayout(script: source.scriptURL)
                    try CompanionStore.removeBible(CompanionStore.load(layout).set, from: layout, io: io)
                }
            } catch { failed.append((source.scriptURL, error)) }
        }
        return Outcome(layout: layout, failedRemovals: failed)
    }

    /// The open document of `url`, if any.
    @MainActor
    static func openDocument(_ url: URL) -> FountainDocument? {
        NSDocumentController.shared.documents.compactMap { $0 as? FountainDocument }
            .first { $0.fileURL.map { FountainDocument.sameFile($0, url) } ?? false }
    }

    /// Every open document under `folder` takes up its (new) project: they share one session.
    @MainActor
    static func joinOpenDocuments(under folder: URL) -> [FountainDocument] {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        var joined: [FountainDocument] = []
        for case let document as FountainDocument in NSDocumentController.shared.documents {
            guard let url = document.fileURL, url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) else { continue }
            document.syncProjectMembership()
            joined.append(document)
        }
        return joined
    }
}

/// The state of the creation / merge sheet (one view, two modes). Everything the sheet shows is derived from the plan.
@MainActor
@Observable
final class MigrationModel {
    enum Mode: Equatable { case create, merge }

    let mode: Mode
    /// Create: the chosen folder (the project root). Merge: the project's root.
    var folder: URL
    var name: String
    private(set) var discovery = MigrationDiscovery()
    private(set) var isLoading = false
    private(set) var plan: BibleMergePlan
    var decisions: [BibleConflict.ID: BibleMergeDecision] = [:]
    private(set) var separate: Set<String> = []
    private(set) var failure: String?
    private(set) var isRunning = false
    /// Merge mode: the project and the one script whose bible is merged.
    let session: ProjectSession?
    let mergeScript: URL?
    var storeIO = StoreIO()
    /// Called once when the sheet has done its work: the outcome, and a warning when an old bible could not be removed.
    var onFinished: (Outcome, String?) -> Void = { _, _ in }
    var onCancel: () -> Void = {}

    enum Outcome: Equatable { case created(sheets: Int, scripts: Int), merged(sheets: Int) }

    private let baseBible: BibleFile
    private let baseFingerprints: [String: String]

    // MARK: Creating

    /// Create mode for `folder`. `load()` (or `loadNow()`) lists it.
    init(createIn folder: URL) {
        mode = .create
        self.folder = folder
        name = folder.lastPathComponent
        existing = BibleMigration.projectAround(folder)
        session = nil
        mergeScript = nil
        baseBible = BibleFile()
        baseFingerprints = [:]
        plan = BibleMerge.plan(base: BibleFile(), incoming: [])
    }

    /// Merge mode: the companion bible of `script` into the bible of `session`'s project.
    init(merge script: URL, into session: ProjectSession) {
        mode = .merge
        folder = session.layout.root
        name = ProjectIndex.displayName(of: session.relativePath(of: script) ?? script.lastPathComponent)
        self.session = session
        mergeScript = script
        baseBible = session.bible
        var fingerprints: [String: String] = [:]
        for entry in session.bible.entries {
            if let image = entry.image, let data = session.imageData(image) { fingerprints[image] = BibleMigration.fingerprint(data) }
        }
        baseFingerprints = fingerprints
        plan = BibleMerge.plan(base: session.bible, baseImageFingerprints: fingerprints, incoming: [])
        let path = session.relativePath(of: script) ?? script.lastPathComponent
        if let source = BibleMigration.loadSource(script: script, path: path, recorded: session.bible.migrated) {
            discovery = MigrationDiscovery(scripts: [], sources: [source])
        }
        replan()
    }

    /// Lists the chosen folder off the main actor.
    func load() {
        guard mode == .create else { return }
        isLoading = true
        let folder = folder
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { BibleMigration.discover(folder: folder) }.value
            guard let self, self.folder == folder else { return }
            self.apply(found)
        }
    }

    /// The same, now (tests, captures).
    func loadNow() {
        guard mode == .create else { return }
        apply(BibleMigration.discover(folder: folder))
    }

    private func apply(_ found: MigrationDiscovery) {
        discovery = found
        isLoading = false
        replan()
    }

    /// The folder was changed with Choose…: the name follows it until the author typed a name of their own.
    func choose(folder newFolder: URL) {
        let followsFolder = name == folder.lastPathComponent
        folder = newFolder
        existing = BibleMigration.projectAround(newFolder)
        if followsFolder { name = newFolder.lastPathComponent }
        decisions = [:]
        separate = []
        discovery = MigrationDiscovery()
        load()
    }

    // MARK: Plan

    /// The bibles that move in (those with sheets), in the folder's order.
    var incoming: [BibleIncoming] {
        discovery.sources.filter(\.hasSheets).map {
            BibleIncoming(scriptPath: $0.scriptPath, scriptName: $0.scriptName, bible: $0.bible, imageFingerprints: $0.fingerprints)
        }
    }

    private func replan() {
        plan = BibleMerge.plan(base: baseBible, baseImageFingerprints: baseFingerprints, incoming: incoming, separate: separate)
        let alive = Set(plan.conflicts.map(\.id))
        decisions = decisions.filter { alive.contains($0.key) }
    }

    func setSeparate(_ id: String, _ on: Bool) {
        if on { separate.insert(id) } else { separate.remove(id) }
        replan()
    }

    func decide(_ id: BibleConflict.ID, _ decision: BibleMergeDecision) { decisions[id] = decision }

    var undecided: Int { plan.undecided(decisions).count }
    var scriptCount: Int { mode == .create ? discovery.scripts.count : (session?.index.scripts.count ?? 0) }
    var bibleCount: Int { discovery.sources.filter(\.hasSheets).count }
    var collectionCount: Int { Set(discovery.scripts.compactMap(\.collection)).count }
    /// Portrait files that move.
    var portraitCount: Int { discovery.sources.reduce(0) { $0 + $1.fingerprints.count } }

    // MARK: Primary action

    /// Why the primary button is disabled, or nil when it is not.
    var blocker: String? {
        if mode == .create {
            if !ProjectStore.isValidName(name) { return Loc.string("migrate.name.invalid") }
            if existingProject { return Loc.string("migrate.name.exists") }
        } else if session?.isReadOnly == true {
            return Loc.string("migrate.readOnly")
        }
        if isLoading || isRunning { return Loc.string("migrate.working") }
        if plan.overLimit { return Loc.format("migrate.overLimit", maxBibleEntries) }
        if undecided > 0 { return Loc.string("migrate.hint.decide") }
        return nil
    }

    var canRun: Bool { blocker == nil }

    /// The project (or ambiguity) the chosen folder already lies in: read when the folder is set, not at every redraw.
    private(set) var existing: ProjectDiscovery?
    var existingProject: Bool { existing != nil }

    /// The result's sheet count and the project's script count (the footer).
    var resultSheets: Int { plan.counts.resultSheets }

    func run() {
        guard canRun else { return }
        guard case .success(let merged) = plan.apply(decisions) else { return }
        isRunning = true
        failure = nil
        let target: BibleMigration.Target = mode == .create ? .create(folder: folder, name: name) : .merge(session!)
        do {
            let outcome = try BibleMigration.run(target: target, merged: merged, sources: discovery.sources, io: storeIO)
            if mode == .create { _ = BibleMigration.joinOpenDocuments(under: folder) }
            isRunning = false
            let warning = outcome.failedRemovals.first.map { Loc.format("migrate.status.removalFailed", ProjectSession.describe($0.error)) }
            onFinished(
                mode == .create ? .created(sheets: merged.bible.entries.count, scripts: scriptCount) : .merged(sheets: merged.bible.entries.count),
                warning)
        } catch {
            isRunning = false
            failure = Loc.format(mode == .create ? "migrate.error.create" : "migrate.error.merge", ProjectSession.describe(error))
        }
    }
}

extension BibleMigration {
    /// The project (or the ambiguity) that `folder` already lies in, found as a script of that folder would find it.
    static func projectAround(_ folder: URL) -> ProjectDiscovery? {
        switch ProjectLocator.find(forScript: folder.appendingPathComponent("x.fountain")) {
        case .loose: return nil
        case let found: return found
        }
    }
}
