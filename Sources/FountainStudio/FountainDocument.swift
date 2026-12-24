import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import FountainStore

enum DocumentError: LocalizedError {
    case notUTF8
    /// The companion folder was written by a newer major format (I6): it is read-only.
    case companionsReadOnly(format: Int)

    var errorDescription: String? {
        switch self {
        case .notUTF8: return Loc.string("document.error.notUTF8")
        case .companionsReadOnly(let n): return Loc.format("document.error.companionsReadOnly", n)
        }
    }
    var recoverySuggestion: String? {
        switch self {
        case .notUTF8: return Loc.string("document.error.notUTF8.hint")
        case .companionsReadOnly: return Loc.string("document.error.companionsReadOnly.hint")
        }
    }
}

/// One screenplay: a plain `.fountain` file (D4). The editor's text storage holds exactly the file's
/// text, so the bytes written are the bytes read unless the author edited (I2).
@MainActor
final class FountainDocument: NSDocument {
    let controller: FountainEditorController
    let session = SessionModel()

    /// Asked when the file changed on disk while the document has unsaved edits: true = reload from disk.
    /// A test seam; the app asks with an alert.
    var confirmReload: (FountainDocument) -> Bool = { document in document.askToReload() }

    /// Modification date of the disk version already offered to the author (so one change asks once).
    private var askedAbout: Date?

    // MARK: Companions (Step 4b)

    /// `<script>.fountainstudio/` as loaded; the Store reads and writes it (FORMAT.md).
    var companions: CompanionSet {
        syncCompanionsWithFileURL()
        return companionStorage
    }
    private var companionStorage = CompanionSet()
    /// What `syncRevision` last put into the editor (the locked draft is not re-read for an unrelated companion change).
    var revisionKey = ""
    /// JSON files with changes not yet on disk, and plain files (portraits, version texts) waiting to go with them.
    private(set) var companionsDirty: CompanionDirty = []
    private(set) var companionChanges = CompanionFileChanges()
    /// The bytes of the three JSON files as last read or written: a different disk state is an external edit.
    private var companionBaseline = CompanionFingerprint()
    private var askedAboutCompanions: CompanionFingerprint?
    private(set) var companionPresenter: CompanionPresenter?
    /// What the Electron import did, until the shell has shown it.
    private(set) var importOutcome: ElectronMigration.Outcome?
    private var importSheetPending = false

    /// The write door. A test seam: fault-injection tests give it a hook.
    var storeIO = StoreIO()
    /// Backups kept beside the script (0...20, default 3): the value Settings > General stores.
    var backupCount: Int { Preferences.shared.backupCount }
    /// Asked when companion files changed on disk while the document holds unsaved companion changes.
    var confirmCompanionReload: (FountainDocument) -> Bool = { document in document.askToReloadCompanions() }

    override init() {
        // Notes are not laid out in the page (D13; the margin display is Step 3b): hidden unless the author turns them on.
        var options = EditorOptions()
        DisplayDefaults.load(into: &options)
        controller = FountainEditorController(text: "", options: options)
        super.init()
        undoManager = controller.undoManager
        controller.onTextChanged = { [weak self] in self?.textDidChange() }
        controller.onRevisionMarksChanged = { [weak self] in self?.revisionMarksChanged() }
        // The words at the right of the completion rows come from the UI catalog (EN + FR, I9).
        controller.completionTagLabel = { Loc.string("completion.tag." + $0.rawValue) }
        session.format = controller.options.format
        session.onViewChoicesChanged = { [weak self] in self?.viewChoicesChanged() }
        session.display = Self.display(of: controller.options)
        // The project index follows the live text of this script (I-P6).
        session.onAnalysisChanged = { [weak self] in self?.projectSession?.documentAnalysisChanged() }
        // Edits by tools that do not coordinate their writes are caught when the app comes back to the front.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleExternalCompanionChange() }
        }
    }

    private var activationObserver: (any NSObjectProtocol)?

    static func display(of o: EditorOptions) -> SessionModel.Display {
        var d = SessionModel.Display()
        d.typewriter = o.typewriter
        d.sceneNumbers = o.showSceneNumbers
        d.sectionsAndSynopses = o.showSections && o.showSynopses
        d.notes = o.showNotes
        d.boneyard = o.showBoneyard
        d.formatted = o.formatted
        d.zoom = o.zoom
        d.paperWhite = o.paper == .white
        return d
    }

    /// The script the companions were read from or written for. A recovered document (system relaunch after a
    /// crash) reads its text from the autosave file and only then gets its real `fileURL`: the companions are
    /// then read from beside the real script.
    private var companionsSource: URL?

    /// The text and the companions are read at different moments of NSDocument's own flow (a recovered
    /// document gets its real `fileURL` after the read): whoever uses the companions first makes them match.
    private func syncCompanionsWithFileURL() {
        guard !suppressCompanionReload, let url = fileURL, !Self.sameFile(url, companionsSource) else { return }
        openCompanions(for: url)
    }

    static func sameFile(_ a: URL, _ b: URL?) -> Bool {
        guard let b else { return false }
        return a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }
    private var suppressCompanionReload = false

    override var fileURL: URL? {
        didSet {
            MainActor.assumeIsolated {
                guard !suppressCompanionReload, let url = fileURL, url != oldValue else { return }
                if !Self.sameFile(url, companionsSource) { openCompanions(for: url) } else { registerCompanionPresenter() }
                syncProjectMembership()
            }
        }
    }

    // MARK: Project (plan step 3a)

    /// The project this script belongs to (`ProjectLocator.find`), shared with the other windows of it; nil for a
    /// loose script, which has no bible (plan Q2): its companion bible waits, untouched, for a migration.
    private(set) var projectSession: ProjectSession?
    /// This script's path below the project root while it is a member.
    private(set) var projectPath: String?

    /// Joins, changes or leaves the project according to where the file is now. Cheap when nothing changed.
    func syncProjectMembership() {
        guard let url = fileURL else { leaveProject(); return }
        guard case .project(let root, let folderName) = ProjectLocator.find(forScript: url) else { leaveProject(); return }
        let layout = ProjectLayout(root: root, folderName: folderName)
        if let current = projectSession, current.key == ProjectSession.key(for: layout) {
            let path = current.relativePath(of: url)
            if path != projectPath { projectPath = path; current.documentMoved(self) }
            return
        }
        leaveProject()
        let joined = ProjectSession.attach(self, to: layout)
        projectSession = joined
        projectPath = joined.relativePath(of: url)
        joined.documentMoved(self)
        // The companion keeps its own bible until a migration: the Bible view offers it (banner), nothing reads it.
        mirrorCompanionBible()
    }

    /// What the Bible view says about this script's own companion bible: its sheet count (empty / unreadable = 0). A
    /// companion bible the project already recorded as migrated (same script path, same SHA-256 of its bytes) counts as
    /// none: no banner, nothing reads it; its files are removed by the next companion write (`addLeftoverBibleCleanup`).
    func mirrorCompanionBible(in project: ProjectSession? = nil) {
        session.companionBibleSheets = companionBibleIsMigrated(in: project ?? projectSession) ? 0 : companionStorage.bible.entries.count
    }

    /// Whether `project` holds an exact record of this script's companion `bible.json` as read from disk.
    func companionBibleIsMigrated(in project: ProjectSession?) -> Bool {
        guard let project, let url = fileURL, let path = project.relativePath(of: url), let bytes = companionBaseline.bible,
            !project.bible.migrated.isEmpty
        else { return false }
        return project.bible.migrated.contains(BibleMigrationRecord(script: path, sha256: BibleMigration.fingerprint(bytes)))
    }

    /// The lazy cleanup, same rule as `project.json` -> `script.json`: opening never writes; the companion write that
    /// happens anyway also removes a migrated companion bible (its portraits, `bible.json`, an empty `bible/`), and an empty
    /// `bible/` folder a killed removal left behind. Removals go last in the Store's order. Nothing is written for it alone.
    private func addLeftoverBibleCleanup() {
        guard let project = projectSession, let url = fileURL, !companionsDirty.isEmpty || !companionChanges.isEmpty,
            companionStorage.newerFormat == nil
        else { return }
        let layout = CompanionLayout(script: url)
        if companionBibleIsMigrated(in: project), companionStorage.health(.bible) == .ok {
            companionsDirty.insert(.bibleRemoved)
            for path in CompanionStore.portraitPaths(of: companionStorage.bible) {
                companionChanges.writes.removeAll { $0.path == path }
                if !companionChanges.removals.contains(path) { companionChanges.removals.append(path) }
            }
        } else if !FileManager.default.fileExists(atPath: layout.bibleFile.path),
            let left = try? FileManager.default.contentsOfDirectory(atPath: layout.bibleFolder.path), left.isEmpty
        {
            companionsDirty.insert(.bibleRemoved)
        }
    }

    private func leaveProject() {
        guard let current = projectSession else { return }
        projectSession = nil
        projectPath = nil
        current.detach(self)
        // A loose script has no bible: the view offers to create a project.
        session.bible = BibleFile()
        session.bibleReadOnly = true
        session.bibleSelection = nil
        mirrorCompanionBible()
    }

    override class var autosavesInPlace: Bool { true }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }

    // MARK: Read / write (I2)

    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        // `canConcurrentlyReadDocuments` is false: NSDocument reads on the main thread.
        try MainActor.assumeIsolated {
            let text = decodeFountainText(data)
            // Invalid UTF-8 would be replaced by U+FFFD and written back as different bytes: refuse instead.
            guard data.elementsEqual(text.utf8) else { throw DocumentError.notUTF8 }
            controller.load(text: text)
            session.documentName = displayName
            session.isEdited = false
            session.textChanged(controller.lex)
            // A revert or a change on disk replaces the text without the editor's edit notification.
            shellWindowController?.readAloud.textChanged()
        }
    }

    nonisolated override func data(ofType typeName: String) throws -> Data {
        MainActor.assumeIsolated { Data(controller.encodedBytes()) }
    }

    nonisolated override func read(from url: URL, ofType typeName: String) throws {
        try super.read(from: url, ofType: typeName)
        MainActor.assumeIsolated { openCompanions(for: url) }
    }

    /// Order of one save (the Store explains why companions come before the text): previous text copied aside,
    /// companions written, text published by NSDocument itself (safe write, metadata kept), backup chain
    /// rotated. Autosave-elsewhere (untitled documents) writes the text only.
    nonisolated override func writeSafely(to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType) throws {
        try MainActor.assumeIsolated {
            guard operation != .autosaveElsewhereOperation else {
                try super.writeSafely(to: url, ofType: typeName, for: operation)
                return
            }
            syncCompanionsWithFileURL()
            if viewStateHeld, FileManager.default.fileExists(atPath: CompanionLayout(script: url).folder.path) {
                companionsDirty.insert(.project)
            }
            addLeftoverBibleCleanup()
            let copying = operation == .saveAsOperation || operation == .saveToOperation
            let source = copying ? fileURL.flatMap { Self.sameFile($0, url) ? nil : $0 } : nil
            let request = DocumentSaveRequest(
                script: url, newText: Data(controller.encodedBytes()), backupCount: backupCount, set: companionStorage,
                dirty: companionsDirty, changes: companionChanges, copyCompanionsFrom: source,
                rotationInterval: operation == .autosaveInPlaceOperation ? BackupChain.autosaveInterval : nil)
            let result = try DocumentSaver.save(request, io: storeIO) {
                try super.writeSafely(to: url, ofType: typeName, for: operation)
            }
            if operation != .saveToOperation {
                companionStorage = result.set
                if result.companionsWritten { companionsDirty = []; companionChanges = CompanionFileChanges(); viewStateHeld = false }
                companionBaseline = CompanionStore.fingerprint(CompanionLayout(script: url))
                askedAboutCompanions = nil
                companionsSource = url
                mirrorCompanionBible()
            }
            if let failure = result.backupError { session.statusMessage = Loc.format("document.backup.failed", failure) }
            registerCompanionPresenter(for: url)
        }
    }

    /// Another place a script is written to by NSDocument itself: a rename or move follows the folder.
    override func move(to url: URL, completionHandler: (((any Error)?) -> Void)?) {
        let old = fileURL
        let io = storeIO
        suppressCompanionReload = true
        super.move(to: url) { error in
            MainActor.assumeIsolated {
                self.suppressCompanionReload = false
                if error == nil {
                    if let old {
                        do { try CompanionFolder.move(from: old, to: url, io: io) } catch {
                            self.session.statusMessage = Loc.format("document.companions.moveFailed", "\(error)")
                        }
                    }
                    self.companionsSource = url
                    self.companionBaseline = CompanionStore.fingerprint(CompanionLayout(script: url))
                    self.registerCompanionPresenter(for: url)
                    self.syncProjectMembership()
                }
            }
            completionHandler?(error)
        }
    }

    // MARK: Companion state

    /// The one door for changes to companion data (project view state, bible, versions). Refuses while the
    /// project is read-only (newer format). `change` returns which files it modified.
    func updateCompanions(
        _ change: (inout CompanionSet) -> CompanionDirty, files: CompanionFileChanges = CompanionFileChanges()
    ) throws {
        syncCompanionsWithFileURL()
        if let n = companionStorage.newerFormat { throw DocumentError.companionsReadOnly(format: n) }
        var marked = change(&companionStorage)
        guard !marked.isEmpty || !files.isEmpty else { return }
        // A view choice made while no folder existed waits in memory; another companion write carries it along.
        if viewStateHeld { marked.insert(.project); viewStateHeld = false }
        companionsDirty.formUnion(marked)
        // One pending operation per file (the Store writes first, removes last): the newest wins.
        for write in files.writes {
            companionChanges.removals.removeAll { $0 == write.path }
            companionChanges.writes.removeAll { $0.path == write.path }
            companionChanges.writes.append(write)
        }
        for path in files.removals {
            companionChanges.writes.removeAll { $0.path == path }
            if !companionChanges.removals.contains(path) { companionChanges.removals.append(path) }
        }
        updateChangeCount(.changeDone)
        companionsDidChange(reloaded: false)
    }

    /// A migration moved this script's bible into a project: removes the companion's own bible (portraits it named,
    /// `bible.json`, an empty `bible/`) through the Store's write path, NOW, through this document's own companion state
    /// (never behind an open document's back; the text and the other companion files are untouched and nothing is marked
    /// edited). Throws when the companion is read-only or a step fails (then nothing further is removed).
    func removeCompanionBible(io: StoreIO) throws {
        syncCompanionsWithFileURL()
        guard let url = fileURL else { return }
        let layout = CompanionLayout(script: url)
        companionStorage = try CompanionStore.removeBible(companionStorage, from: layout, io: io)
        companionBaseline = CompanionStore.fingerprint(layout)
        askedAboutCompanions = nil
        session.bibleImageRevision += 1
        mirrorCompanionBible()
    }

    /// The explicit repair rewrote `versions/index.json` on disk: the document takes the repaired index and its bytes as
    /// the baseline (not an external edit).
    func versionsIndexRepaired() {
        guard let url = fileURL else { return }
        let loaded = CompanionStore.load(CompanionLayout(script: url))
        companionStorage.versions = loaded.set.versions
        companionStorage.health[.versionsIndex] = loaded.set.health[.versionsIndex]
        companionBaseline.versionsIndex = loaded.fingerprint.versionsIndex
        askedAboutCompanions = nil
        revisionKey = ""
        companionsDidChange(reloaded: false)
    }

    /// A view choice (grouping, filter, lanes, colour) changed in memory while no companion folder existed:
    /// the folder is not created for it (FORMAT.md), the choice goes to disk with the next companion write.
    private(set) var viewStateHeld = false

    /// Mirrors the companions into the window state. `reloaded`: the folder was (re)read, so the view choices
    /// stored in `script.json` are put back too.
    private func companionsDidChange(reloaded: Bool) {
        if reloaded { revisionKey = "" }
        defer { syncRevision() }
        session.assistant = companionStorage.project.assistant
        if let project = projectSession {
            // A member's sheets are the project's; its companion bible waits for the merge (banner in the Bible view).
            project.mirror(into: self)
        } else {
            // A loose script has no bible (Q2): nothing is mirrored, the companion's is only counted for the empty state.
            session.bible = BibleFile()
            session.bibleReadOnly = true
            session.bibleSelection = nil
        }
        mirrorCompanionBible()
        if reloaded {
            session.bibleImageRevision += 1
            let v = companionStorage.project.view
            session.restoreViewChoices(
                grouping: BoardGrouping(rawValue: v.corkboard.grouping.rawValue) ?? .act, filter: v.corkboard.filter,
                lanes: TimelineLanes(rawValue: v.timeline.lanes.rawValue) ?? .characters,
                colour: SceneColourMode(rawValue: v.corkboard.colorMode.rawValue) ?? .intExt)
        }
    }

    /// The window's Board / Timeline choices -> `script.json` (`view.corkboard`, `view.timeline`), per script.
    /// No folder is created for them: with none on disk and no other companion change pending they stay in memory
    /// (`viewStateHeld`) until a companion write or a save into an existing folder takes them along.
    func viewChoicesChanged() {
        syncCompanionsWithFileURL()
        guard companionStorage.newerFormat == nil else { return }
        let grouping = CorkboardGrouping(rawValue: session.boardGrouping.rawValue) ?? .act
        let lanes = TimelineLanesChoice(rawValue: session.timelineLanes.rawValue) ?? .characters
        let colour = CorkboardColourMode(rawValue: session.colourMode.rawValue) ?? .intExt
        let apply: (inout CompanionSet) -> Void = { set in
            set.project.view.corkboard.grouping = grouping
            set.project.view.corkboard.filter = sanitizeViewFilter(self.session.boardFilter)
            set.project.view.corkboard.colorMode = colour
            set.project.view.timeline.lanes = lanes
            if let mode = TimelineColourMode(rawValue: colour.rawValue) { set.project.view.timeline.colorMode = mode }
        }
        var probe = companionStorage
        apply(&probe)
        guard probe.project != companionStorage.project else { return }
        let folderExists = fileURL.map { FileManager.default.fileExists(atPath: CompanionLayout(script: $0).folder.path) } ?? false
        if folderExists || !companionsDirty.isEmpty || !companionChanges.isEmpty {
            try? updateCompanions({ apply(&$0); return .project })
        } else {
            apply(&companionStorage)
            viewStateHeld = true
        }
    }

    /// Reads the folder beside `url`, importing the Electron companions first when there is no folder yet.
    func openCompanions(for url: URL) {
        let layout = CompanionLayout(script: url)
        // NSDocument may set `fileURL` before and after the read: the second pass finds the folder the first
        // one imported and must not forget the outcome.
        if !Self.sameFile(url, companionsSource) { importOutcome = nil }
        companionsSource = url
        if let outcome = ElectronMigration.importIfNeeded(script: url, io: storeIO) {
            importOutcome = outcome
            importSheetPending = !outcome.report.isEmpty
            session.statusMessage = outcome.writeError == nil
                ? Self.importSummary(outcome) : Loc.string("document.import.failed")
        }
        BackupChain.recover(text: url, keep: backupCount, layout: layout, io: storeIO)
        let loaded = CompanionStore.load(layout)
        companionStorage = loaded.set
        companionBaseline = loaded.fingerprint
        companionsDirty = []
        companionChanges = CompanionFileChanges()
        askedAboutCompanions = nil
        if let n = companionStorage.newerFormat { session.statusMessage = Loc.format("document.companions.newer", n) }
        viewStateHeld = false
        companionsDidChange(reloaded: true)
        registerCompanionPresenter(for: url)
        syncProjectMembership()
    }

    static func importSummary(_ o: ElectronMigration.Outcome) -> String {
        Loc.format("import.summary", Loc.count("import.sheets", o.sheets), Loc.count("import.versions", o.versions))
    }

    /// The lines of the notes sheet: what the old files held that the new folder could not carry.
    static func importNotes(_ report: ImportReport, limit: Int = 12) -> String {
        var lines = report.items.prefix(limit).map { item -> String in
            let what = Loc.string("import.kind." + item.kind.rawValue)
            let count = item.count > 1 ? " ×\(item.count)" : ""
            return "• \(what): \(item.path)\(count)"
        }
        if report.items.count > limit { lines.append(Loc.count("import.more", report.items.count - limit)) }
        return lines.joined(separator: "\n")
    }

    private func registerCompanionPresenter(for url: URL? = nil) {
        let target = url ?? fileURL
        guard let target else { return }
        let folder = CompanionLayout(script: target).folder
        // Kept as it is while it watches the right folder: re-adding a presenter in the middle of an
        // external replace would miss the events that follow.
        if let current = companionPresenter, current.presentedItemURL == folder, FileManager.default.fileExists(atPath: folder.path) { return }
        if let current = companionPresenter { NSFileCoordinator.removeFilePresenter(current); companionPresenter = nil }
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let presenter = CompanionPresenter(folder: folder, document: self)
        NSFileCoordinator.addFilePresenter(presenter)
        companionPresenter = presenter
    }

    /// Compares the folder on disk with what was loaded or written. Public to the tests.
    func handleExternalCompanionChange() {
        syncCompanionsWithFileURL()
        guard let url = fileURL else { return }
        let layout = CompanionLayout(script: url)
        let disk = CompanionStore.fingerprint(layout)
        guard disk != companionBaseline else { return }
        if companionsDirty.isEmpty && companionChanges.isEmpty {
            reloadCompanions(from: layout)
        } else if askedAboutCompanions != disk {
            askedAboutCompanions = disk
            if confirmCompanionReload(self) { reloadCompanions(from: layout) }
        }
    }

    private func reloadCompanions(from layout: CompanionLayout) {
        let loaded = CompanionStore.load(layout)
        companionStorage = loaded.set
        companionBaseline = loaded.fingerprint
        companionsDirty = []
        companionChanges = CompanionFileChanges()
        askedAboutCompanions = nil
        session.statusMessage = loaded.set.newerFormat.map { Loc.format("document.companions.newer", $0) }
            ?? Loc.string("document.companions.reloaded")
        viewStateHeld = false
        companionsDidChange(reloaded: true)
        registerCompanionPresenter()
        companionsReloaded += 1
    }

    /// Counts reloads (tests, and views that must refresh).
    private(set) var companionsReloaded = 0

    private func askToReloadCompanions() -> Bool {
        let alert = NSAlert()
        alert.messageText = Loc.format("document.companions.external.title", displayName ?? "")
        alert.informativeText = Loc.string("document.external.message")
        alert.addButton(withTitle: Loc.string("document.external.keep"))
        alert.addButton(withTitle: Loc.string("document.external.reload"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// An explicit save (⌘S, Save As, closing with Save) also writes the project's pending changes: its own call,
    /// after the document's save transaction has ended (I-P5). Timed autosaves leave the project to its own timer.
    override func save(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        super.save(to: url, ofType: typeName, for: saveOperation) { error in
            MainActor.assumeIsolated {
                if error == nil, saveOperation != .autosaveInPlaceOperation, saveOperation != .autosaveElsewhereOperation {
                    self.flushProject()
                }
            }
            completionHandler(error)
        }
    }

    /// Writes the project's pending changes; a failure is shown in this window's status bar (and stays pending).
    func flushProject() {
        guard let projectSession else { return }
        do { try projectSession.flush() } catch {
            session.statusMessage = Loc.format("project.write.failed", ProjectSession.describe(error))
        }
    }

    override func close() {
        leaveProject()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver); self.activationObserver = nil }
        if let current = companionPresenter { NSFileCoordinator.removeFilePresenter(current); companionPresenter = nil }
        super.close()
    }

    /// The Electron import notes, shown once as a sheet when the window is up.
    override func showWindows() {
        super.showWindows()
        guard importSheetPending, let outcome = importOutcome, let window = shellWindowController?.window else { return }
        importSheetPending = false
        let alert = NSAlert()
        alert.messageText = Loc.string("import.notes.title")
        alert.informativeText = Loc.string("import.notes.message") + "\n\n" + Self.importNotes(outcome.report)
        alert.addButton(withTitle: Loc.string("import.notes.ok"))
        alert.beginSheetModal(for: window)
    }

    // MARK: State

    private func textDidChange() {
        shellWindowController?.readAloud.textChanged()
        session.textChanged(controller.lex)
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        session.isEdited = isDocumentEdited
    }

    // MARK: Windows

    override func makeWindowControllers() {
        let wc = DocumentWindowController(document: self)
        addWindowController(wc)
    }

    var shellWindowController: DocumentWindowController? {
        windowControllers.first as? DocumentWindowController
    }

    // MARK: External edits (NSFilePresenter)

    nonisolated override func presentedItemDidChange() {
        // NSDocument's own reaction (silent reload when unedited, a prompt only at the next save when
        // edited) is replaced by one rule: unedited reloads, edited asks now.
        Task { @MainActor in self.handleExternalChange() }
    }

    /// Compares the file on disk with the text held. Public to the tests.
    func handleExternalChange() {
        handleExternalCompanionChange()
        guard let url = fileURL, let disk = try? Data(contentsOf: url) else { return }
        // (Not `url.resourceValues`: a URL object caches what it read.)
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if disk.elementsEqual(controller.encodedBytes()) {
            fileModificationDate = modified
            return
        }
        if !isDocumentEdited {
            reload(from: url)
        } else if askedAbout != modified {
            askedAbout = modified
            if confirmReload(self) { reload(from: url) }
        }
    }

    private func reload(from url: URL) {
        guard let type = fileType else { return }
        do {
            try revert(toContentsOf: url, ofType: type)
            askedAbout = nil
        } catch {
            presentError(error)
        }
    }

    private func askToReload() -> Bool {
        let alert = NSAlert()
        alert.messageText = Loc.format("document.external.title", displayName ?? "")
        alert.informativeText = Loc.string("document.external.message")
        alert.addButton(withTitle: Loc.string("document.external.keep"))
        alert.addButton(withTitle: Loc.string("document.external.reload"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// Maps the plain Fountain type to `FountainDocument` (the Info.plist names the class too).
@MainActor
final class FountainDocumentController: NSDocumentController {
    override func documentClass(forType typeName: String) -> AnyClass? { FountainDocument.self }
    override var defaultType: String? { FountainDocument.fountainType }
}

extension FountainDocument {
    static let fountainType = "com.exalandru.fountainstudio.fountain-screenplay"
}

/// Watches the companion folder for edits by other applications (coordinated writes). Uncoordinated edits
/// are caught when the app becomes active and before every save (`handleExternalCompanionChange`).
final class CompanionPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = FilePresenterQueue.make("com.exalandru.fountainstudio.companion-presenter")
    private weak var document: FountainDocument?

    @MainActor init(folder: URL, document: FountainDocument) {
        presentedItemURL = folder
        self.document = document
    }

    private func changed() {
        Task { @MainActor [weak document] in document?.handleExternalCompanionChange() }
    }
    func presentedItemDidChange() { changed() }
    func presentedSubitemDidChange(at url: URL) { changed() }
    func presentedSubitemDidAppear(at url: URL) { changed() }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        changed(); completionHandler(nil)
    }
}
