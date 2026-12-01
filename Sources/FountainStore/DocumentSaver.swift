import Foundation

public struct DocumentSaveRequest: Sendable {
    /// Where the text is published.
    public var script: URL
    /// The bytes about to be published (a save that changes nothing makes no backup).
    public var newText: Data
    public var backupCount: Int
    public var set: CompanionSet
    public var dirty: CompanionDirty
    public var changes: CompanionFileChanges
    /// Save As / Save To: the script whose companion folder travels with the copy.
    public var copyCompanionsFrom: URL?
    /// nil: every save that changes the text rotates the backup chain (an explicit save). Otherwise the chain
    /// rotates only when its last rotation is at least this old (autosave in place, which saves every few
    /// seconds and would otherwise turn the chain into the last minute of typing).
    public var rotationInterval: TimeInterval?
    public var now: Date

    public init(
        script: URL, newText: Data, backupCount: Int = BackupChain.defaultCount, set: CompanionSet = CompanionSet(),
        dirty: CompanionDirty = [], changes: CompanionFileChanges = CompanionFileChanges(), copyCompanionsFrom: URL? = nil,
        rotationInterval: TimeInterval? = nil, now: Date = Date()
    ) {
        self.script = script; self.newText = newText; self.backupCount = backupCount; self.set = set
        self.dirty = dirty; self.changes = changes; self.copyCompanionsFrom = copyCompanionsFrom
        self.rotationInterval = rotationInterval; self.now = now
    }
}

public struct DocumentSaveResult: Sendable {
    /// The companions as they are on disk after the save (health refreshed).
    public var set: CompanionSet
    /// True when the companion JSON / plain files were written (the dirty flags can be cleared).
    public var companionsWritten: Bool
    /// The text is published; shifting the backup chain failed. Nothing is lost: the pending copy stays and
    /// the next save or open finishes the rotation. Never thrown (the text save succeeded).
    public var backupError: String?
}

/// The save sequence of one document (I3). The text itself is published by the caller (`publishText`:
/// NSDocument's own safe write in the app), so the Store orders the rest around it:
///
///     1  finish / drop what a killed save left (`.backup-pending`, stale temporaries)
///     2  copy the previous text to `.backup-pending`            (only if the text changes, count > 0)
///     3  companions: plain files, versions index, bible, script.json (and the folder copy of a Save As)
///     4  publish the text                                        <- failure: pending dropped, throw
///     5  shift the backup chain, pending -> slot 1               <- failure: reported, retried later
///
/// DECISION POINT (plan Step 4 STOP, docs/ARCHITECTURE.md): companions BEFORE text. A failure of 2 or 3
/// aborts the save before the text moves, so NSDocument sees a clean failure and its modification-date
/// bookkeeping stays true; the only step after the publish (5) is retryable by construction and never
/// throws. Text first would put a throwing step after NSDocument's publish.
public enum DocumentSaver {
    public static func save(
        _ request: DocumentSaveRequest, io: StoreIO, publishText: () throws -> Void
    ) throws -> DocumentSaveResult {
        let layout = CompanionLayout(script: request.script)
        var result = DocumentSaveResult(set: request.set, companionsWritten: false, backupError: nil)
        if request.set.isReadOnly {
            // A newer-format project is never written (I6): not the JSON, not the backups.
            if let source = request.copyCompanionsFrom { try? CompanionFolder.copy(from: source, to: request.script, io: io) }
            try publishText()
            return result
        }
        BackupChain.recover(text: request.script, keep: request.backupCount, layout: layout, io: io)
        CompanionStore.sweepTemporaries(layout, io: io)

        var pending: BackupChain.Pending?
        if request.copyCompanionsFrom == nil, BackupChain.clamp(request.backupCount) > 0,
            BackupChain.isDue(layout, interval: request.rotationInterval, now: request.now),
            let previous = try? Data(contentsOf: request.script), previous != request.newText
        {
            pending = try BackupChain.prepare(text: request.script, layout: layout, io: io)
        }
        var createdFolder = false
        do {
            if let source = request.copyCompanionsFrom {
                createdFolder = !io.exists(layout.folder)
                try CompanionFolder.copy(from: source, to: request.script, io: io)
            }
            if !request.dirty.isEmpty || !request.changes.isEmpty {
                result.set = try CompanionStore.write(
                    request.set, dirty: request.dirty, changes: request.changes, to: layout, io: io)
                result.companionsWritten = true
            }
            try publishText()
        } catch {
            if let pending { BackupChain.discard(pending, io: io) }
            if createdFolder { try? io.remove(layout.folder) }
            throw error
        }
        if let pending {
            do { try BackupChain.commit(pending, keep: request.backupCount, layout: layout, io: io, stamp: request.now) } catch {
                result.backupError = String(describing: error)
            }
        }
        return result
    }
}

/// Moving a companion folder with its script.
public enum CompanionFolder {
    public enum Failure: Error, Equatable, Sendable { case destinationExists }

    /// Save As / Save To: the folder of `source` is copied beside `destination`. The copy is built under a
    /// temporary name and renamed into place, so the destination folder is never half copied. An existing
    /// folder at the destination (a script being replaced) is NOT deleted: it is moved to
    /// `<name>.fountainstudio.replaced` (numbered when that exists).
    public static func copy(from source: URL, to destination: URL, io: StoreIO) throws {
        let from = CompanionLayout(script: source), to = CompanionLayout(script: destination)
        guard from.folder.standardizedFileURL != to.folder.standardizedFileURL, io.exists(from.folder) else { return }
        let parent = to.folder.deletingLastPathComponent()
        try io.createDirectory(parent)
        let temporary = parent.appendingPathComponent(".\(to.folder.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        do {
            try io.copy(from.folder, temporary)
            // A pending backup of the source belongs to the source's save, not to the copy.
            let backups = temporary.appendingPathComponent("backups")
            try io.remove(backups.appendingPathComponent(BackupChain.pendingName))
            try io.remove(backups.appendingPathComponent(BackupChain.partialName))
            if io.exists(to.folder) {
                var aside = parent.appendingPathComponent(to.folder.lastPathComponent + ".replaced")
                var n = 2
                while io.exists(aside) {
                    aside = parent.appendingPathComponent(to.folder.lastPathComponent + ".replaced \(n)")
                    n += 1
                }
                try io.rename(to.folder, aside)
            }
            try io.rename(temporary, to.folder)
        } catch {
            try? io.remove(temporary)
            throw error
        }
        try? io.syncDirectory(parent)
    }

    /// The script was renamed or moved: its folder follows. Nothing is done when there is no folder; an
    /// existing folder at the new name is left alone and reported.
    public static func move(from source: URL, to destination: URL, io: StoreIO) throws {
        let from = CompanionLayout(script: source), to = CompanionLayout(script: destination)
        guard from.folder.standardizedFileURL != to.folder.standardizedFileURL, io.exists(from.folder) else { return }
        guard !io.exists(to.folder) else { throw Failure.destinationExists }
        try io.rename(from.folder, to.folder)
        try? io.syncDirectory(to.folder.deletingLastPathComponent())
    }
}
