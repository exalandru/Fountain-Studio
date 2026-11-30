import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import FountainStore
import Observation

/// State of the Versions sheet (mockup states `versions` and `vempty`). The list is the document's index; the comparison
/// of the selected version with the CURRENT text is computed off the main actor and applied if still wanted.
@MainActor
@Observable
final class VersionsModel {
    /// One line of the list.
    struct Row: Identifiable, Equatable {
        var id: String
        var name: String
        var date: Double
        var stats: VersionStats
        var file: String
    }

    let documentName: String
    let folderName: String
    @ObservationIgnored weak var document: FountainDocument?

    var nameField = ""
    private(set) var rows: [Row] = []
    var selectedID: String? { didSet { if selectedID != oldValue { selectedRow = nil; compare() } } }
    var selectedRow: Int?
    private(set) var comparison: VersionComparison?
    private(set) var comparing = false
    /// Lines added / removed against now, per version id (filled in the background).
    private(set) var lineChanges: [String: (added: Int, removed: Int)] = [:]
    /// What the folder holds on disk (nil until read): a banner and the recoverable versions when the index is damaged.
    private(set) var catalog: VersionCatalog?
    var renaming: String?
    var renameText = ""
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?

    init(document: FountainDocument) {
        self.document = document
        let name = document.displayName ?? "Untitled"
        documentName = document.fileURL == nil ? name : (name as NSString).deletingPathExtension
        folderName = ((document.fileURL?.deletingPathExtension().lastPathComponent) ?? name) + ".fountainstudio"
        reload()
        if let first = rows.first { selectedID = first.id }
        inspect()
    }

    var isSaved: Bool { document?.fileURL != nil }
    var isReadOnly: Bool { document?.companions.isReadOnly ?? false }
    var damaged: Bool {
        guard let catalog else { return false }
        return catalog.status != .ok || catalog.issues.contains { if case .orphanRecoverable = $0 { return true } else { return false } }
    }
    var canTake: Bool { isSaved && !isReadOnly && !(document?.versionsIndexDamaged ?? true) }
    var recoverableCount: Int { catalog?.versions.count ?? 0 }

    func reload() {
        guard let document else { return }
        let entries: [VersionEntry] = document.versionsIndexDamaged ? (catalog?.versions ?? []) : document.companions.versions.versions
        rows = entries.map { Row(id: $0.id, name: $0.name, date: $0.date, stats: $0.stats, file: $0.file) }
        if let selectedID, !rows.contains(where: { $0.id == selectedID }) { self.selectedID = rows.first?.id }
        computeLineChanges()
    }

    /// Reads the folder (off the main actor) for the damaged-index banner.
    func inspect() {
        guard let url = document?.fileURL else { return }
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { VersionStore.inspect(CompanionLayout(script: url)) }.value
            guard let self else { return }
            self.catalog = found
            if self.document?.versionsIndexDamaged == true { self.reload() }
        }
    }

    var selectedEntry: Row? { rows.first { $0.id == selectedID } }

    // MARK: Actions

    func take() {
        guard let document, canTake else { return }
        if let entry = document.takeVersion(named: nameField) {
            nameField = ""
            reload()
            selectedID = entry.id
        }
    }

    func beginRename(_ row: Row) { renaming = row.id; renameText = row.name }

    func commitRename() {
        guard let document, let id = renaming else { return }
        renaming = nil
        if renameText.trimmingCharacters(in: .whitespaces).isEmpty { return }
        if document.renameVersion(id: id, to: renameText) { reload() }
    }

    func delete(_ row: Row) {
        guard let document else { return }
        if document.deleteVersion(id: row.id) {
            reload()
            if selectedID == row.id { selectedID = rows.first?.id }
        }
    }

    func repair() {
        guard let document, document.repairVersions() else { return }
        inspect()
        reload()
        if selectedID == nil { selectedID = rows.first?.id }
    }

    // MARK: Comparison with now

    /// The text of the selected version, the current text; the comparison runs off the main actor.
    func compare() {
        generation += 1
        let mine = generation
        task?.cancel()
        comparison = nil
        guard let document, let row = selectedEntry, let text = text(of: row) else { return }
        let now = document.controller.text
        comparing = true
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { VersionComparison(versionText: text, currentText: now) }.value
            guard let self, self.generation == mine, !Task.isCancelled else { return }
            self.comparison = result
            self.comparing = false
            // The first scene that changed is the one shown.
            self.selectedRow = result.rows.firstIndex { $0.status != .same } ?? result.rows.indices.first
        }
    }

    private func text(of row: Row) -> String? {
        guard let document else { return nil }
        if let entry = document.companions.versions.versions.first(where: { $0.id == row.id }) { return document.versionText(entry) }
        // A recoverable version of a damaged index: its file, read as it is.
        guard let url = document.fileURL else { return nil }
        return VersionStore.text(of: row.file, in: CompanionLayout(script: url))
    }

    /// `+14 / −6 lines` of every version against now, one after the other so the list shows them as they arrive.
    private func computeLineChanges() {
        guard let document else { return }
        statsTask?.cancel()
        let now = document.controller.text
        let jobs: [(String, String)] = rows.compactMap { row in text(of: row).map { (row.id, $0) } }
        statsTask = Task { [weak self] in
            for (id, text) in jobs {
                if Task.isCancelled { return }
                let d = await Task.detached(priority: .utility) { diffLines(text, now) }.value
                guard let self else { return }
                self.lineChanges[id] = (d.added, d.removed)
            }
        }
    }

    // MARK: Restore

    var selectedSceneRow: VersionSceneRow? {
        guard let comparison, let i = selectedRow, comparison.rows.indices.contains(i) else { return nil }
        return comparison.rows[i]
    }

    var canRestoreScene: Bool {
        guard let comparison, let row = selectedSceneRow else { return false }
        return comparison.restoreSceneEdit(for: row) != nil
    }

    var canRestoreVersion: Bool { comparison.map { !$0.isIdentical } ?? false }

    /// Restore this version: the whole text becomes the version's, ONE text edit, one undo step.
    func restoreVersion() -> Bool {
        guard let document, let comparison, canRestoreVersion else { return false }
        return document.restore(comparison.restoreVersionEdit(), actionKey: "versions.undo.restoreVersion")
    }

    func restoreScene() -> Bool {
        guard let document, let comparison, let row = selectedSceneRow, let edit = comparison.restoreSceneEdit(for: row) else { return false }
        return document.restore(edit, actionKey: "versions.undo.restoreScene")
    }
}
