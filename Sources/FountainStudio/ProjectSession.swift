import AppKit
import FountainAppModel
import FountainCore
import FountainStore

/// The live model of ONE project, shared by every window of its scripts (plan I-P4, D-A). It is a plain
/// main-actor object, not `@Observable`: it pushes its state into the `SessionModel` of each attached document
/// (`mirror(into:)`), and the views keep observing those, as they always did.
///
/// Ownership: it owns the five project files as loaded (`files`), what is not yet on disk (`dirty`, `changes`), the
/// fingerprint of what disk held when it last looked (`baseline`), ONE `UndoManager` for the project's edits, the
/// project index, and the write. A document never writes the project, and a project write never happens inside a
/// document's save (I-P5): `flush()` is its own call.
///
/// Lifetime: created by the first document that attaches (`attach`), dropped when the last one detaches (after one
/// last write). Registry key: the standardized, symlink-resolved path of the `.fountainproject` folder.
@MainActor
final class ProjectSession {
    // MARK: Registry

    private static var registry: [String: ProjectSession] = [:]
    /// Every live session (the app flushes them all at quit).
    static var live: [ProjectSession] { Array(registry.values) }

    static func key(for layout: ProjectLayout) -> String {
        layout.folder.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The session of `layout`, created (and read from disk) when none exists; `document` is attached to it.
    static func attach(_ document: FountainDocument, to layout: ProjectLayout) -> ProjectSession {
        let key = key(for: layout)
        let session: ProjectSession
        if let existing = registry[key] {
            session = existing
        } else {
            session = ProjectSession(layout: ProjectLayout(root: layout.root.resolvingSymlinksInPath().standardizedFileURL, folderName: layout.folderName), key: key)
            registry[key] = session
        }
        session.add(document)
        return session
    }

    /// Writes every session's pending changes. Returns the sessions that could not be written, with the error:
    /// the caller shows them (nothing is swallowed).
    static func flushAll() -> [(session: ProjectSession, error: any Error)] {
        live.compactMap { session in
            do { try session.flush(); return nil } catch { return (session, error) }
        }
    }

    /// Shows a failure that no window can show any more (the last document closed). A test seam.
    static var presentFailure: (String) -> Void = { message in
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.addButton(withTitle: Loc.string("project.write.ok"))
        alert.runModal()
    }

    // MARK: State

    let layout: ProjectLayout
    let key: String
    private(set) var files: ProjectSet
    /// The bytes of the five JSON files as last read or written: a different disk state is an external edit.
    private(set) var baseline: ProjectFingerprint
    private(set) var dirty: ProjectDirty = []
    private(set) var changes = ProjectFileChanges()
    /// ONE undo stack for the project's own edits (D-C): the window returns it while it shows the Bible.
    let undoManager: UndoManager = {
        let manager = UndoManager()
        manager.levelsOfUndo = 200
        return manager
    }()
    /// The write door; a test seam (fault injection).
    var storeIO = StoreIO()
    /// Asked once per disk version when the project's JSON changed on disk while changes are pending: true = reload.
    var confirmReload: (ProjectSession) -> Bool = { $0.askToReload() }
    /// The `autosaveSeconds` preference (0 = only on the explicit events). A test seam.
    var autosaveSeconds: () -> Int = { Preferences.shared.autosaveSeconds }
    /// How often the project was re-read from disk (tests, and views that must refresh).
    private(set) var reloads = 0
    private(set) var lastWriteError: (any Error)?
    private var askedAbout: ProjectFingerprint?
    private var writeTask: Task<Void, Never>?

    private struct Weak { weak var document: FountainDocument? }
    private var attached: [Weak] = []
    var attachedDocuments: [FountainDocument] { attached.compactMap(\.document) }

    // Index
    private(set) var index = ProjectIndex()
    private var membership: ProjectMembership?
    private var cache = ProjectIndexCache()
    private var indexGeneration = 0
    private var indexTask: Task<Void, Never>?
    private var needsRescan = true
    /// Counts applied index builds (tests wait on it).
    private(set) var indexBuilds = 0

    private(set) var presenters: [ProjectPresenter] = []
    private var activationObserver: (any NSObjectProtocol)?

    private init(layout: ProjectLayout, key: String) {
        self.layout = layout
        self.key = key
        let loaded = ProjectStore.load(layout)
        files = loaded.set
        baseline = loaded.fingerprint
    }

    // MARK: Reading

    var bible: BibleFile { files.bible }
    var manifest: ManifestFile { files.manifest }
    var world: WorldFile { files.world }
    var canon: CanonFile { files.canon }
    var ideas: IdeasFile { files.ideas }
    var isReadOnly: Bool { files.isReadOnly }
    /// The project's name: the manifest's, else the project folder's without its extension.
    var name: String {
        if !files.manifest.name.isEmpty { return files.manifest.name }
        let folder = layout.folderName
        return folder.lowercased().hasSuffix(".fountainproject") ? String(folder.dropLast(".fountainproject".count)) : folder
    }
    var readOnlyMessage: String { Loc.format("project.error.readOnly", files.newerFormat ?? 0) }

    /// The path of `url` below the project root, nil when it is not inside it.
    func relativePath(of url: URL) -> String? {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = layout.root.path.hasSuffix("/") ? layout.root.path : layout.root.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    /// A portrait: a write still waiting for the next flush, else the file in `bible/`.
    func imageData(_ name: String) -> Data? { plainData(name, in: "bible/") }

    /// A mood image of the Brief: a write still waiting, else the file in `moods/`.
    func moodData(_ name: String) -> Data? { plainData(name, in: "moods/") }

    private func plainData(_ name: String, in folder: String) -> Data? {
        let path = folder + name
        if let pending = changes.writes.last(where: { $0.path == path }) { return pending.data }
        if changes.removals.contains(path) { return nil }
        let directory = folder == "moods/" ? layout.moodsFolder : layout.bibleFolder
        return try? Data(contentsOf: directory.appendingPathComponent(name))
    }

    // MARK: Attach / detach

    private func add(_ document: FountainDocument) {
        guard !attached.contains(where: { $0.document === document }) else { return }
        attached.removeAll { $0.document == nil }
        attached.append(Weak(document: document))
        if attached.count == 1 { startWatching() }
        mirror(into: document)
        if let newer = files.newerFormat { document.session.statusMessage = Loc.format("project.newer", newer) }
        scheduleIndex(rescan: true, after: .zero)
    }

    /// Takes `document` out. The last one out writes what is pending, and the session goes.
    func detach(_ document: FountainDocument) {
        guard attached.contains(where: { $0.document === document }) else { return }
        attached.removeAll { $0.document == nil || $0.document === document }
        document.session.projectIndex = nil
        document.session.projectName = nil
        document.session.projectScriptPath = nil
        document.session.canon = CanonFile()
        document.session.ideas = IdeasFile()
        document.session.manifest = ManifestFile()
        document.session.world = WorldFile()
        document.shellWindowController?.synchronizeWindowTitleWithDocumentName()
        if attached.isEmpty {
            do { try flush() } catch { Self.presentFailure(Loc.format("project.write.failed", Self.describe(error))) }
            stopWatching()
            indexTask?.cancel()
            writeTask?.cancel()
            if Self.registry[key] === self { Self.registry[key] = nil }
        } else {
            scheduleIndex(rescan: true, after: .zero)
        }
    }

    /// A script or a collection was created inside the project (plan step 4): the index lists the folder again.
    func scriptsChanged() { scheduleIndex(rescan: true, after: .zero) }

    /// A document's path inside the project changed (a move within the project): the index follows.
    func documentMoved(_ document: FountainDocument) {
        mirror(into: document)
        scheduleIndex(rescan: true, after: .zero)
    }

    /// Puts the project into a window's state: the sheets (the selection is kept while its sheet exists), the
    /// read-only flag, the name, the index.
    func mirror(into document: FountainDocument, imagesChanged: Bool = false) {
        let s = document.session
        s.bible = files.bible
        s.canon = files.canon
        s.ideas = files.ideas
        s.manifest = files.manifest
        s.world = files.world
        s.bibleReadOnly = files.isReadOnly
        s.projectName = name
        s.projectScriptPath = document.projectPath
        s.projectIndex = index
        document.mirrorCompanionBible(in: self)
        if let selected = s.bibleSelection, !files.bible.entries.contains(where: { $0.id == selected }) { s.bibleSelection = nil }
        if imagesChanged { s.bibleImageRevision += 1 }
        // The window's title is "Script — Project" while the script is a member.
        document.shellWindowController?.synchronizeWindowTitleWithDocumentName()
    }

    private func broadcast(imagesChanged: Bool = false) {
        for document in attachedDocuments { mirror(into: document, imagesChanged: imagesChanged) }
    }

    private func say(_ message: String) {
        for document in attachedDocuments { document.session.statusMessage = message }
    }

    // MARK: Editing

    /// One edit of the project's files: the new value of each file it touches (nil = untouched) and the plain files that
    /// go with it (portraits of `bible/`, mood images of `moods/`).
    private struct Edit {
        var bible: BibleFile?
        var manifest: ManifestFile?
        var world: WorldFile?
        var canon: CanonFile?
        var ideas: IdeasFile?
        var images: [BibleImageChange] = []
        var folder = "bible/"
    }

    /// Applies `change` to the bible; false (and no undo step) when it changes nothing or cannot be done. The edit
    /// is one step of the PROJECT's undo manager; no document is marked edited.
    @discardableResult
    func editBible(_ actionKey: String, images: [BibleImageChange] = [], _ change: (inout BibleFile) -> Bool) -> Bool {
        var next = files.bible
        guard change(&next) else { return false }
        return apply(Edit(bible: next, images: images), actionKey: actionKey)
    }

    /// The same for `manifest.json` (Brief, collection notes, the assistant switches); `images` are mood images.
    @discardableResult
    func editManifest(_ actionKey: String, images: [BibleImageChange] = [], _ change: (inout ManifestFile) -> Bool) -> Bool {
        var next = files.manifest
        guard change(&next) else { return false }
        return apply(Edit(manifest: next, images: images, folder: "moods/"), actionKey: actionKey)
    }

    /// The same for `world.json`.
    @discardableResult
    func editWorld(_ actionKey: String, _ change: (inout WorldFile) -> Bool) -> Bool {
        var next = files.world
        guard change(&next) else { return false }
        return apply(Edit(world: next), actionKey: actionKey)
    }

    /// The same for `canon.json` (plan step 8: Accept, Replace, Reject, remove a fact): ONE undo step of the project's manager.
    @discardableResult
    func editCanon(_ actionKey: String, _ change: (inout CanonFile) -> Bool) -> Bool {
        var next = files.canon
        guard change(&next) else { return false }
        return apply(Edit(canon: next), actionKey: actionKey)
    }

    /// An edit of the sheets AND the canon as one undo step ("Create sheet and accept").
    @discardableResult
    func editSheetsAndCanon(_ actionKey: String, _ change: (inout BibleFile, inout CanonFile) -> Bool) -> Bool {
        var bible = files.bible
        var canon = files.canon
        guard change(&bible, &canon) else { return false }
        return apply(Edit(bible: bible, canon: canon), actionKey: actionKey)
    }

    /// The same for `ideas.json` (plan step 9: create, edit, move, tag, delete a card): ONE undo step of the project's manager. The
    /// sparring cache is not part of the step (see `apply`).
    @discardableResult
    func editIdeas(_ actionKey: String, _ change: (inout IdeasFile) -> Bool) -> Bool {
        var next = files.ideas
        guard change(&next) else { return false }
        return apply(Edit(ideas: next), actionKey: actionKey)
    }

    /// An edit of the cards AND the sheets as one undo step ("→ Bible note": the sheet is made and the card removed).
    @discardableResult
    func editIdeasAndBible(_ actionKey: String, _ change: (inout IdeasFile, inout BibleFile) -> Bool) -> Bool {
        var ideas = files.ideas
        var bible = files.bible
        guard change(&ideas, &bible) else { return false }
        return apply(Edit(bible: bible, ideas: ideas), actionKey: actionKey)
    }

    /// The result of one sparring run: the list of one kind for one card and the date the run STARTED (a card edited meanwhile
    /// is then newer than the result: it shows as stale). A cache, not an author's edit: no undo step is recorded and the cards
    /// are not touched.
    @discardableResult
    func setSparring(card id: String, kind: SparringKind, list: SparringList) -> Bool {
        if files.isReadOnly { say(readOnlyMessage); return false }
        var entry = files.ideas.sparring[id] ?? SparringEntry()
        entry.setList(list, for: kind)
        files.ideas.sparring[id] = entry
        dirty.insert(.ideas)
        broadcast()
        scheduleWrite()
        return true
    }

    /// The result of a canon extraction: the proposals cache and the date of the analysis. A cache, not an author's edit: no
    /// undo step is recorded (the facts and the rejected keys are not touched).
    @discardableResult
    func setProposals(_ items: [CanonProposal], analyzedAt: Double) -> Bool {
        if files.isReadOnly { say(readOnlyMessage); return false }
        files.canon.proposals.items = items
        files.canon.proposals.analyzedAt = analyzedAt
        dirty.insert(.canon)
        broadcast()
        scheduleWrite()
        return true
    }

    private func apply(_ edit: Edit, actionKey: String) -> Bool {
        if files.isReadOnly { say(readOnlyMessage); return false }
        // What the undo step puts back: the files this edit touches as they are now, and the images as they are now.
        let old = Edit(
            bible: edit.bible == nil ? nil : files.bible, manifest: edit.manifest == nil ? nil : files.manifest,
            world: edit.world == nil ? nil : files.world, canon: edit.canon == nil ? nil : files.canon,
            ideas: edit.ideas == nil ? nil : files.ideas,
            images: edit.images.map { BibleImageChange(name: $0.name, data: plainData($0.name, in: edit.folder)) }, folder: edit.folder)
        var pending = ProjectFileChanges()
        for image in edit.images {
            let path = edit.folder + image.name
            if let data = image.data { pending.writes.append((path: path, data: data)) } else { pending.removals.append(path) }
        }
        if let bible = edit.bible { files.bible = bible; dirty.insert(.bible) }
        if let manifest = edit.manifest { files.manifest = manifest; dirty.insert(.manifest) }
        if let world = edit.world { files.world = world; dirty.insert(.world) }
        if let canon = edit.canon { files.canon = canon; dirty.insert(.canon) }
        // The sparring cache is not undoable: an edit (and its undo) changes the cards and leaves the cache as it is now.
        if var ideas = edit.ideas { ideas.sparring = files.ideas.sparring; files.ideas = ideas; dirty.insert(.ideas) }
        // One pending operation per file (the Store writes first, removes last): the newest wins.
        for write in pending.writes {
            changes.removals.removeAll { $0 == write.path }
            changes.writes.removeAll { $0.path == write.path }
            changes.writes.append(write)
        }
        for path in pending.removals {
            changes.writes.removeAll { $0.path == path }
            if !changes.removals.contains(path) { changes.removals.append(path) }
        }
        broadcast(imagesChanged: !edit.images.isEmpty)
        undoManager.registerUndo(withTarget: self) { session in
            MainActor.assumeIsolated { _ = session.apply(old, actionKey: actionKey) }
        }
        undoManager.setActionName(Loc.string(actionKey))
        scheduleWrite()
        return true
    }

    // MARK: Migration

    /// A bible migration's write (plan step 3b): the merged bible and the portraits it names go to disk NOW, in the
    /// Store's order (portraits, then `bible.json`); the caller removes the companions' bibles only after this returned.
    /// Not an author's edit: no undo step is recorded and the stack is cleared (an undo would step back over the merge
    /// while the old bibles are gone). A failure restores the state held before and throws; nothing is half applied in memory.
    func applyMigration(_ merged: BibleFile, writes: [(path: String, data: Data)], removals: [String]) throws {
        if files.isReadOnly { throw ProjectStoreError.readOnly(format: files.newerFormat ?? 0) }
        try flush()
        let saved = files
        files.bible = merged
        dirty = [.bible]
        changes = ProjectFileChanges()
        changes.writes = writes
        changes.removals = removals
        do { try flush() } catch {
            files = saved
            dirty = []
            changes = ProjectFileChanges()
            throw error
        }
        undoManager.removeAllActions()
        broadcast(imagesChanged: true)
    }

    // MARK: Writing

    /// Debounced by the `autosaveSeconds` preference; 0 = only on the explicit events (`flush`).
    private func scheduleWrite() {
        writeTask?.cancel()
        let seconds = autosaveSeconds()
        guard seconds > 0 else { writeTask = nil; return }
        writeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            do { try self.flush() } catch { self.say(Loc.format("project.write.failed", Self.describe(error))) }
        }
    }

    /// Writes what is pending, now (an explicit save of any attached document, the last window closing, quit).
    /// Nothing pending = no disk access. A failure keeps everything pending and is thrown.
    func flush() throws {
        writeTask?.cancel()
        writeTask = nil
        guard !dirty.isEmpty || !changes.isEmpty else { return }
        do {
            files = try ProjectStore.write(files, dirty: dirty, changes: changes, to: layout, io: storeIO)
            baseline = ProjectStore.fingerprint(layout)
            dirty = []
            changes = ProjectFileChanges()
            askedAbout = nil
            lastWriteError = nil
        } catch {
            lastWriteError = error
            throw error
        }
    }

    var hasPendingChanges: Bool { !dirty.isEmpty || !changes.isEmpty }

    static func describe(_ error: any Error) -> String { (error as? LocalizedError)?.errorDescription ?? "\(error)" }

    // MARK: External edits

    /// Compares the project's JSON on disk with what was loaded or written. No pending change: reload silently and
    /// tell the windows. Pending changes: ask once per disk version (Keep mine / Reload). Public to the tests.
    func handleExternalChange() {
        let disk = ProjectStore.fingerprint(layout)
        guard disk != baseline else { return }
        if !hasPendingChanges {
            reload(announce: Loc.string("project.reloaded"))
        } else if askedAbout != disk {
            askedAbout = disk
            if confirmReload(self) { reload(announce: Loc.string("project.reloaded")) }
        }
    }

    private func reload(announce: String) {
        let loaded = ProjectStore.load(layout)
        files = loaded.set
        baseline = loaded.fingerprint
        dirty = []
        changes = ProjectFileChanges()
        askedAbout = nil
        writeTask?.cancel()
        writeTask = nil
        // The recorded steps describe the files that were just replaced: undoing them would resurrect old state.
        undoManager.removeAllActions()
        reloads += 1
        broadcast(imagesChanged: true)
        say(files.newerFormat.map { Loc.format("project.newer", $0) } ?? announce)
    }

    private func askToReload() -> Bool {
        let alert = NSAlert()
        alert.messageText = Loc.format("project.external.title", name)
        alert.informativeText = Loc.string("document.external.message")
        alert.addButton(withTitle: Loc.string("document.external.keep"))
        alert.addButton(withTitle: Loc.string("document.external.reload"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func startWatching() {
        // The project's JSON: an external edit is compared with the fingerprint. The root: a script that appears,
        // goes or changes triggers a rescan (debounced); what happens inside `.fountainstudio` and
        // `.fountainproject` folders does not.
        presenters = [
            ProjectPresenter(folder: layout.folder) { [weak self] _ in self?.handleExternalChange() },
            ProjectPresenter(folder: layout.root) { [weak self] url in self?.rootChanged(url) },
        ]
        for presenter in presenters { NSFileCoordinator.addFilePresenter(presenter) }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleExternalChange()
                self?.scheduleIndex(rescan: true, after: .zero)
            }
        }
    }

    private func stopWatching() {
        for presenter in presenters { NSFileCoordinator.removeFilePresenter(presenter) }
        presenters = []
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
    }

    /// A change somewhere below the project root. Public to the tests.
    func rootChanged(_ url: URL?) {
        guard let url else { scheduleIndex(rescan: true, after: .milliseconds(500)); return }
        let inside = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let rootCount = layout.root.pathComponents.count
        let below = inside.count > rootCount ? Array(inside[rootCount...]) : []
        if below.contains(where: { $0.lowercased().hasSuffix(".fountainstudio") || $0.lowercased().hasSuffix(".fountainproject") }) {
            if below.contains(where: { $0.lowercased().hasSuffix(".fountainproject") }) { handleExternalChange() }
            return
        }
        scheduleIndex(rescan: true, after: .milliseconds(500))
    }

    // MARK: Index (D-B, I-P6)

    /// An attached document's analysis changed: the index follows its live text (no disk scan needed).
    func documentAnalysisChanged() { scheduleIndex(rescan: false, after: .milliseconds(200)) }

    private func scheduleIndex(rescan: Bool, after delay: Duration) {
        if rescan { needsRescan = true }
        indexTask?.cancel()
        indexTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.buildIndex()
        }
    }

    /// Rebuilds the index now and waits for it (open, tests). `rescan`: list the project's scripts again.
    func reindexNow(rescan: Bool = true) async {
        if rescan { needsRescan = true }
        indexTask?.cancel()
        indexTask = nil
        await buildIndex()
    }

    /// The live analysis of every attached document, keyed by its path below the root (once it has one).
    private func liveAnalyses() -> [String: ScriptAnalysis] {
        var out: [String: ScriptAnalysis] = [:]
        for document in attachedDocuments {
            guard let path = document.projectPath, document.session.baselineWords != nil else { continue }
            out[path] = document.session.analysis
        }
        return out
    }

    private func buildIndex() async {
        indexGeneration += 1
        let generation = indexGeneration
        let rescan = needsRescan || membership == nil
        let (root, known, cache, live) = (layout.root, rescan ? nil : membership, self.cache, liveAnalyses())
        let result = await Task.detached(priority: .userInitiated) {
            ProjectIndexer.build(root: root, membership: known, live: live, cache: cache)
        }.value
        // A newer build started meanwhile: its result is the one that counts.
        guard generation == indexGeneration else { return }
        if rescan { needsRescan = false }
        membership = result.membership
        self.cache = result.cache
        index = result.index
        indexBuilds += 1
        for document in attachedDocuments {
            document.session.projectIndex = index
            document.shellWindowController?.projectIndexChanged()
        }
    }
}

/// Watches a folder for outside edits (coordinated writes; uncoordinated ones are caught when the app comes back to
/// the front).
final class ProjectPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = FilePresenterQueue.make("com.exalandru.fountainstudio.project-presenter")
    private let handler: @MainActor @Sendable (URL?) -> Void

    init(folder: URL, handler: @escaping @MainActor @Sendable (URL?) -> Void) {
        presentedItemURL = folder
        self.handler = handler
    }

    private func changed(_ url: URL?) {
        let handler = handler
        Task { @MainActor in handler(url) }
    }
    func presentedItemDidChange() { changed(nil) }
    func presentedSubitemDidChange(at url: URL) { changed(url) }
    func presentedSubitemDidAppear(at url: URL) { changed(url) }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        changed(url); completionHandler(nil)
    }
}

/// Builds the `ProjectIndex`: the project's scripts (`ProjectScanner`, I-P2), each with its analysis. Live
/// analyses of open documents win (I-P6); the others are read from disk with `decodeFountainText` and analysed
/// here (called off the main actor), reusing the cache while (path, size, modification date) are unchanged.
enum ProjectIndexer {
    struct Result: Sendable {
        var index: ProjectIndex
        var membership: ProjectMembership
        var cache: ProjectIndexCache
    }

    /// `membership` nil = scan the root now.
    nonisolated static func build(
        root: URL, membership: ProjectMembership?, live: [String: ScriptAnalysis], cache: ProjectIndexCache
    ) -> Result {
        let found = membership ?? ProjectScanner.scan(root: root)
        var next = ProjectIndexCache()
        var scripts: [ProjectIndexScript] = []
        for member in found.members {
            let analysis: ScriptAnalysis
            var fileDate: Date?
            if let liveAnalysis = live[member.relativePath] {
                analysis = liveAnalysis
                let url = root.appendingPathComponent(member.relativePath)
                fileDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            } else {
                let url = root.appendingPathComponent(member.relativePath)
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                    let size = (attributes[.size] as? NSNumber)?.intValue, let modified = attributes[.modificationDate] as? Date
                else { continue }
                fileDate = modified
                let stamp = ProjectIndexCache.Stamp(size: size, modified: modified)
                if let hit = cache.analysis(for: member.relativePath, stamp: stamp) {
                    analysis = hit
                } else {
                    guard let data = try? Data(contentsOf: url) else { continue }
                    analysis = ScriptAnalysis(text: decodeFountainText(data))
                }
                next.entries[member.relativePath] = (stamp, analysis)
            }
            scripts.append(ProjectIndexScript(
                path: member.relativePath, name: ProjectIndex.displayName(of: member.relativePath),
                collection: member.collection, analysis: analysis, modified: fileDate))
        }
        return Result(index: ProjectIndex(scripts: scripts), membership: found, cache: next)
    }
}
