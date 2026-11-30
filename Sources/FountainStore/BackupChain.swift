import Foundation

/// Rotating copies of the previous text, in `<script>.fountainstudio/backups/` (the Electron `.bak`
/// chain: count is the Electron's, `backupCount` 3 by default, 0...20). Policy differs on purpose: the
/// Electron rotated on every save, and saved only on ⌘S; the native app autosaves in place every few
/// seconds, so an autosave rotates only when the last rotation is `autosaveInterval` old. An explicit
/// save always rotates. Slot 1's modification date is the time of the last rotation.
///
///     backups/backup-1.fountain   the text as it was before the last save that changed it
///     backups/backup-2.fountain   the one before ...
///
/// I3: the chain rotates only AFTER the new text is published. So the previous text is first copied to
/// `.backup-pending` (complete or absent: copied as `.backup-pending.partial`, then renamed), the text is
/// published, and only then is the pending copy shifted into slot 1. A save that fails leaves the chain as
/// it was; a kill between publish and shift leaves the pending copy, which `recover` finishes (or discards
/// when the text on disk is still the one it holds).
public enum BackupChain {
    public static let defaultCount = 3
    public static let autosaveInterval: TimeInterval = 10 * 60
    public static let maxCount = 20
    public static let pendingName = ".backup-pending"
    public static let partialName = ".backup-pending.partial"

    public static func clamp(_ count: Int) -> Int { min(maxCount, max(0, count)) }
    public static func slotName(_ index: Int) -> String { "backup-\(index).fountain" }

    public struct Pending: Sendable, Equatable { public let url: URL }

    /// Copies `text` into `backups/` as the pending backup. Returns nil when there is nothing to keep.
    public static func prepare(text: URL, layout: CompanionLayout, io: StoreIO) throws -> Pending? {
        guard io.exists(text) else { return nil }
        let folder = layout.backupsFolder
        try io.createDirectory(folder)
        let partial = folder.appendingPathComponent(partialName)
        let pending = folder.appendingPathComponent(pendingName)
        try? io.remove(partial)
        try io.remove(pending)
        do {
            try io.copy(text, partial)
            try io.syncFile(partial)
            try io.rename(partial, pending)
        } catch {
            try? io.remove(partial)
            throw error
        }
        return Pending(url: pending)
    }

    /// The publish failed: the chain is untouched, the pending copy is dropped.
    public static func discard(_ pending: Pending, io: StoreIO) { try? io.remove(pending.url) }

    /// Shifts the chain down one slot (the oldest falls off) and puts the pending copy in slot 1.
    public static func commit(_ pending: Pending, keep: Int, layout: CompanionLayout, io: StoreIO, stamp: Date = Date()) throws {
        let folder = layout.backupsFolder
        let keep = clamp(keep)
        guard keep > 0 else { try io.remove(pending.url); return }
        try io.remove(folder.appendingPathComponent(slotName(keep)))
        if keep > 1 {
            for i in stride(from: keep - 1, through: 1, by: -1) {
                let from = folder.appendingPathComponent(slotName(i))
                if io.exists(from) { try io.rename(from, folder.appendingPathComponent(slotName(i + 1))) }
            }
        }
        let first = folder.appendingPathComponent(slotName(1))
        try io.rename(pending.url, first)
        try? FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: first.path)
        try? io.syncDirectory(folder)
    }

    /// Whether a save made at `now` rotates the chain: always without an interval, otherwise when slot 1 is
    /// missing or its last rotation is at least `interval` old.
    public static func isDue(_ layout: CompanionLayout, interval: TimeInterval?, now: Date) -> Bool {
        guard let interval else { return true }
        let first = layout.backupsFolder.appendingPathComponent(slotName(1))
        guard let date = (try? FileManager.default.attributesOfItem(atPath: first.path))?[.modificationDate] as? Date
        else { return true }
        return now.timeIntervalSince(date) >= interval
    }

    /// After a kill: a complete pending copy whose text was published is shifted into the chain; one whose
    /// text was not (the file still holds the same bytes) is dropped. Run before every save and at open.
    public static func recover(text: URL, keep: Int, layout: CompanionLayout, io: StoreIO) {
        let pending = layout.backupsFolder.appendingPathComponent(pendingName)
        try? io.remove(layout.backupsFolder.appendingPathComponent(partialName))
        guard io.exists(pending) else { return }
        let held = try? Data(contentsOf: pending)
        let current = try? Data(contentsOf: text)
        if let held, current != held {
            try? commit(Pending(url: pending), keep: keep, layout: layout, io: io)
        } else {
            try? io.remove(pending)
        }
    }

    /// The slots present, newest first (for tests and the future restore UI).
    public static func slots(_ layout: CompanionLayout) -> [URL] {
        (1...maxCount).map { layout.backupsFolder.appendingPathComponent(slotName($0)) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
