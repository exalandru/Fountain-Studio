import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import FountainStore

/// Versions and production revisions. Every change to the versions index, the version files or `project.json`'s
/// revision goes through `updateCompanions` (the one door): it is written with the next save, in the Store's order
/// (version texts -> `versions/index.json` -> `project.json`). A restore is NOT a companion change: it is one text edit
/// on the editor, one undo step (I4).
extension FountainDocument {
    // MARK: Reading

    /// The bytes of a version file: a write still waiting for the next save, else the file in `versions/`; nil when it
    /// is gone (or removed by a pending operation).
    func versionData(_ file: String) -> Data? {
        let path = "versions/" + file
        if let pending = companionChanges.writes.last(where: { $0.path == path }) { return pending.data }
        if companionChanges.removals.contains(path) { return nil }
        guard isContainedFileName(file), let url = fileURL else { return nil }
        return try? Data(contentsOf: CompanionLayout(script: url).versionsFolder.appendingPathComponent(file))
    }

    func versionText(_ entry: VersionEntry) -> String? { versionData(entry.file).map { decodeFountainText($0) } }

    /// The folder holds a versions index nobody can read: version changes wait for the repair.
    var versionsIndexDamaged: Bool {
        if case .damaged = companions.health(.versionsIndex) { return true }
        return false
    }

    /// The locked draft of the production revision, when there is one and its file is readable.
    var lockedVersion: VersionEntry? {
        guard let id = companions.project.revision.versionId else { return nil }
        return companions.versions.versions.first { exactlyEqual($0.id, id) }
    }

    private func say(_ key: String, _ args: CVarArg...) {
        session.statusMessage = args.isEmpty ? Loc.string(key) : String(format: Loc.string(key), locale: Locale.current, arguments: args)
    }

    private func report(_ error: Error) {
        switch error {
        case VersionError.limitReached: say("versions.error.limit", maxVersions)
        case VersionError.notFound: say("versions.error.notFound")
        case VersionError.indexDamaged: say("versions.error.damaged")
        case VersionError.lockedBaseline: say("versions.error.locked")
        case let e as LocalizedError where e.errorDescription != nil: session.statusMessage = e.errorDescription
        default: session.statusMessage = "\(error)"
        }
    }

    // MARK: Take, rename, delete

    private static func newVersionID() -> String { "snap-" + UUID().uuidString.lowercased() }
    private static func nowMilliseconds() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

    /// Plans a version of `text` and the files that go with it, without touching anything.
    private func planTake(name: String, text: String) throws -> (index: VersionsIndex, entry: VersionEntry, files: CompanionFileChanges) {
        if versionsIndexDamaged { throw VersionError.indexDamaged }
        let planned = try planTakeVersion(
            companions.versions, name: name, text: text, id: Self.newVersionID(), now: Self.nowMilliseconds(),
            defaultName: Loc.string("versions.untitled"))
        var files = CompanionFileChanges()
        files.writes.append((path: "versions/" + planned.entry.file, data: Data(text.utf8)))
        return (planned.index, planned.entry, files)
    }

    /// Takes a version of the current text. Nil, with the reason in the status bar, when it cannot be done.
    @discardableResult
    func takeVersion(named name: String) -> VersionEntry? {
        guard fileURL != nil else { say("versions.error.unsaved"); return nil }
        do {
            let plan = try planTake(name: name, text: controller.text)
            try updateCompanions({ $0.versions = plan.index; return .versions }, files: plan.files)
            return plan.entry
        } catch {
            report(error)
            return nil
        }
    }

    @discardableResult
    func renameVersion(id: String, to name: String) -> Bool {
        do {
            if versionsIndexDamaged { throw VersionError.indexDamaged }
            let planned = try planRenameVersion(companions.versions, id: id, name: name)
            var files = CompanionFileChanges()
            if planned.from != planned.to {
                guard let data = versionData(planned.from) else { throw VersionError.notFound }
                files.writes.append((path: "versions/" + planned.to, data: data))
                files.removals.append("versions/" + planned.from)
            }
            try updateCompanions({ $0.versions = planned.index; return .versions }, files: files)
            return true
        } catch {
            report(error)
            return false
        }
    }

    @discardableResult
    func deleteVersion(id: String) -> Bool {
        do {
            if versionsIndexDamaged { throw VersionError.indexDamaged }
            // The locked draft is what the revision marks are measured against: it leaves with the unlock.
            if exactlyEqual(companions.project.revision.versionId ?? "", id) { throw VersionError.lockedBaseline }
            let planned = try planDeleteVersion(companions.versions, id: id)
            var files = CompanionFileChanges()
            files.removals.append("versions/" + planned.file)
            try updateCompanions({ $0.versions = planned.index; return .versions }, files: files)
            return true
        } catch {
            report(error)
            return false
        }
    }

    // MARK: Restore (a text edit, one undo step)

    @discardableResult
    func restore(_ edit: TextEdit, actionKey: String) -> Bool {
        let caret = controller.textView.selectedRange().location
        return controller.applyTextEdits([edit], caret: caret, actionName: Loc.string(actionKey))
    }

    // MARK: Repair

    /// What the folder holds, read-only (the sheet's banner and list while the index is damaged).
    func inspectVersions() -> VersionCatalog? {
        guard let url = fileURL else { return nil }
        return VersionStore.inspect(CompanionLayout(script: url))
    }

    /// The explicit repair of a damaged index (FORMAT.md): rebuilt from the files, previous bytes kept in
    /// `index.json.damaged`; then the document takes the repaired index.
    @discardableResult
    func repairVersions() -> Bool {
        guard let url = fileURL else { return false }
        if companions.isReadOnly { report(DocumentError.companionsReadOnly(format: companions.newerFormat ?? 0)); return false }
        if companionChanges.writes.contains(where: { $0.path.hasPrefix("versions/") }) || companionChanges.removals.contains(where: { $0.hasPrefix("versions/") }) {
            // Changes waiting for the next save would be overwritten by an index read from disk: save first.
            say("versions.error.saveBeforeRepair")
            return false
        }
        do {
            try VersionStore.repair(CompanionLayout(script: url), io: storeIO)
            versionsIndexRepaired()
            return true
        } catch {
            say("versions.error.repairFailed")
            return false
        }
    }

    // MARK: Production revisions (lock, issue, unlock)

    /// The name of a version taken by `issueRevision`: `Blue revision`.
    private func colourName(_ colour: RevisionColour) -> String { Loc.string("revision.colour." + colour.rawValue) }

    /// Locks the script for production: scenes numbered 1...n (one text edit, one undo step), a version of the numbered
    /// text, the revision colour starts at blue. Electron `lockForProduction`.
    func lockForProduction() {
        guard fileURL != nil else { say("revision.saveFirst"); return }
        if companions.project.revision.versionId != nil { say("revision.alreadyLocked"); return }
        // Everything that can refuse comes before the text is touched.
        let dry: (index: VersionsIndex, entry: VersionEntry, files: CompanionFileChanges)
        do { dry = try planTake(name: Loc.string("revision.lockName"), text: controller.text) } catch { report(error); return }
        _ = dry
        let sp = parseScreenplay(controller.lex)
        let edits = planSceneNumbering(source: controller.text, scenes: sp.scenes, mode: .lock)
        if !edits.isEmpty {
            let caret = controller.textView.selectedRange().location
            guard controller.applyTextEdits(edits, caret: caret, actionName: Loc.string("revision.undo.lock")) else { return }
        }
        do {
            let plan = try planTake(name: Loc.string("revision.lockName"), text: controller.text)
            try updateCompanions(
                {
                    $0.versions = plan.index
                    $0.project.revision.versionId = plan.entry.id
                    $0.project.revision.lockedAt = plan.entry.date
                    $0.project.revision.colour = .blue
                    return [.versions, .project]
                }, files: plan.files)
            say("revision.locked", sp.scenes.count, colourName(.blue))
        } catch {
            report(error)
        }
    }

    /// Issues the revision being written: new scenes get their letters (`12A`), a version of the issued text becomes
    /// the locked draft, the colour moves on (blue, pink, yellow, green, goldenrod, buff, salmon, cherry, blue...).
    func issueRevision() {
        guard fileURL != nil, companions.project.revision.versionId != nil else { say("revision.notLocked"); return }
        let colour = companions.project.revision.colour
        do { _ = try planTake(name: "", text: controller.text) } catch { report(error); return }
        let sp = parseScreenplay(controller.lex)
        let edits = planSceneNumbering(source: controller.text, scenes: sp.scenes, mode: .letters)
        if !edits.isEmpty {
            let caret = controller.textView.selectedRange().location
            guard controller.applyTextEdits(edits, caret: caret, actionName: Loc.string("revision.undo.issue")) else { return }
        }
        do {
            let plan = try planTake(name: String(format: Loc.string("revision.issueName"), colourName(colour)), text: controller.text)
            let next = colour.next
            try updateCompanions(
                {
                    $0.versions = plan.index
                    $0.project.revision.versionId = plan.entry.id
                    $0.project.revision.lockedAt = plan.entry.date
                    $0.project.revision.colour = next
                    return [.versions, .project]
                }, files: plan.files)
            say("revision.issued", colourName(colour), colourName(next))
        } catch {
            report(error)
        }
    }

    /// Unlocks: the numbers stay in the screenplay, the marks go, the colour is kept for the next lock.
    func unlockProduction() {
        guard companions.project.revision.versionId != nil else { say("revision.notLocked"); return }
        do {
            try updateCompanions({ $0.project.revision.versionId = nil; $0.project.revision.lockedAt = nil; return .project })
            say("revision.unlocked")
        } catch {
            report(error)
        }
    }

    // MARK: The editor's and the window's view of the revision

    /// `BLUE REVISION - 29/11/26`, upper case, in the interface language (only the UI knows the words and the date).
    static func revisionHeader(colour: RevisionColour, lockedAt: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd/MM/yy"
        let date = f.string(from: Date(timeIntervalSince1970: lockedAt / 1000))
        let name = Loc.string("revision.colour." + colour.rawValue)
        return String(format: Loc.string("revision.pdfHeader"), locale: Locale.current, name, date).uppercased(with: Locale.current)
    }

    /// Puts the project's revision into the editor (marks, header) and the window state (status tag, inspector). Called
    /// whenever the companions changed or were reloaded.
    func syncRevision() {
        let r = companions.project.revision
        guard let entry = lockedVersion else {
            revisionKey = ""
            controller.revision = nil
            session.revision = nil
            session.revisedOffsets = []
            return
        }
        let lockedAt = r.lockedAt ?? entry.date
        let key = "\(entry.id)|\(entry.file)|\(r.colour.rawValue)|\(lockedAt)|\(Locale.current.identifier)"
        if key == revisionKey { return }
        guard let baseline = versionText(entry) else {
            // The locked draft's file is gone: the script reads as unlocked until the author repairs or unlocks.
            controller.revision = nil
            session.revision = nil
            session.revisedOffsets = []
            return
        }
        revisionKey = key
        session.revision = SessionModel.RevisionStatus(colour: r.colour, lockedAt: lockedAt, baselineName: entry.name)
        controller.revision = EditorRevision(baseline: baseline, colour: r.colour, header: Self.revisionHeader(colour: r.colour, lockedAt: lockedAt))
    }

    /// The editor finished comparing with the locked draft: the window's inspector learns which offsets changed.
    func revisionMarksChanged() {
        let lines = controller.lex.lines
        session.revisedOffsets = controller.revisedLines.sorted().compactMap { $0 < lines.count ? lines[$0].from : nil }
    }
}
