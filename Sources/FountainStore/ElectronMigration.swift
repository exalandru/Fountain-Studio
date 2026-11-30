import FountainCore
import Foundation

// One-way import of the Electron build's companions (plan D12, invariant I6). ISOLATED: this file is the
// only one that knows the old names; it is deleted once the owner says his scripts are migrated.
//
// The Electron build kept everything beside the script (src/main/files/{appdata,bible,snapshots}.ts):
//
//     script.fountain.appdata.json        script.fountain.bible.json
//     script.fountain.bible.images/       script.fountain.snapshots/ (index.json + .fountain files)
//     script.fountain.bak, .bak2 ...      (save backups: not imported)
//
// The only other Electron state is in its userData folder: `settings.json` and the AI profiles
// (application preferences, not companions) and `autosave/` (crash-recovery records of unsaved tabs, not
// companions either). None of it is read here. The old files are NEVER modified or deleted.
public enum ElectronMigration {
    public struct Sidecars: Sendable {
        public var script: URL
        public var appdata: URL { sibling(".appdata.json") }
        public var bible: URL { sibling(".bible.json") }
        public var images: URL { sibling(".bible.images") }
        public var snapshots: URL { sibling(".snapshots") }
        func sibling(_ suffix: String) -> URL {
            script.deletingLastPathComponent().appendingPathComponent(script.lastPathComponent + suffix)
        }
        public var snapshotsIndex: URL { snapshots.appendingPathComponent("index.json") }
    }

    /// Largest old JSON file read (the old sanitizers cap far below).
    static let maxJSONBytes = 50_000_000

    public static func sidecars(for script: URL) -> Sidecars? {
        let s = Sidecars(script: script)
        let fm = FileManager.default
        let found = [s.appdata, s.bible, s.images, s.snapshots].contains { fm.fileExists(atPath: $0.path) }
        return found ? s : nil
    }

    public struct Outcome: Sendable {
        public var set: CompanionSet
        public var report: ImportReport
        /// Counts for the author's summary (what was written into the new folder).
        public var sheets: Int
        public var versions: Int
        public var pictures: Int
        public var notes: Int
        /// Set when the new folder could not be written: the data is in `set`, to be written by the next save.
        public var writeError: String?
        public var wrote: Bool
    }

    /// Imports when `<script>.fountainstudio` does not exist and Electron sidecars do. Returns nil when
    /// there is nothing to import. The new folder is built under a temporary name and renamed into place:
    /// a failed or killed import leaves no half folder, and the next open imports again.
    public static func importIfNeeded(script: URL, io: StoreIO, timeZone: TimeZone = .current) -> Outcome? {
        let layout = CompanionLayout(script: script)
        guard !io.exists(layout.folder), let side = sidecars(for: script) else { return nil }
        let fm = FileManager.default
        sweepStaging(beside: script, io: io)
        func text(_ url: URL) -> String? {
            guard let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size <= maxJSONBytes,
                let data = try? Data(contentsOf: url)
            else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        func names(_ url: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }
        }
        let hasBible = fm.fileExists(atPath: side.bible.path)
        let hasIndex = fm.fileExists(atPath: side.snapshotsIndex.path)
        let input = ElectronCompanions(
            appdata: text(side.appdata), bible: text(side.bible), snapshotsIndex: text(side.snapshotsIndex),
            bibleImageFiles: hasBible ? names(side.images) : nil,
            versionFiles: (hasIndex || fm.fileExists(atPath: side.snapshots.path)) ? names(side.snapshots) : nil,
            timeZone: timeZone)
        let result = ElectronImport.run(input)

        var set = CompanionSet()
        var dirty: CompanionDirty = []
        if let p = result.project { set.project = p; dirty.insert(.project) }
        if let b = result.bible { set.bible = b; dirty.insert(.bible) }
        if let v = result.versions { set.versions = v; dirty.insert(.versions) }
        var outcome = Outcome(
            set: set, report: result.report, sheets: set.bible.entries.count, versions: set.versions.versions.count,
            pictures: 0, notes: 0, writeError: nil, wrote: false)
        outcome.notes = result.report.items.count
        guard !dirty.isEmpty else { return outcome }

        // Copies: read from the old place (regular files only: a link is never followed), written new.
        var changes = CompanionFileChanges()
        for copy in result.copies {
            let (sourceDir, targetDir) = copy.kind == .biblePicture ? (side.images, "bible") : (side.snapshots, "versions")
            guard isContainedFileName(copy.from), isContainedFileName(copy.to) else { continue }
            let source = sourceDir.appendingPathComponent(copy.from)
            guard let values = try? source.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true,
                let data = try? Data(contentsOf: source)
            else { continue }
            changes.writes.append((path: targetDir + "/" + copy.to, data: data))
            if copy.kind == .biblePicture { outcome.pictures += 1 }
        }

        // Build the whole folder beside its final place, then rename it in.
        let parent = layout.folder.deletingLastPathComponent()
        let building = CompanionLayout(
            script: parent.appendingPathComponent(".\(UUID().uuidString.prefix(8)).importing").appendingPathComponent("x.fountain"))
        let stage = building.script.deletingLastPathComponent()
        do {
            try io.createDirectory(stage)
            let staged = building.folder
            try CompanionStore.write(set, dirty: dirty, changes: changes, to: building, io: io)
            try io.rename(staged, layout.folder)
            try? io.remove(stage)
            try? io.syncDirectory(parent)
            outcome.wrote = true
        } catch {
            try? io.remove(stage)
            outcome.writeError = String(describing: error)
        }
        return outcome
    }

    /// A killed import leaves its staging folder (`.<id>.importing`, hidden); old ones are removed.
    static func sweepStaging(beside script: URL, age: TimeInterval = 60, now: Date = Date(), io: StoreIO) {
        let parent = script.deletingLastPathComponent()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        where name.hasPrefix(".") && name.hasSuffix(".importing") {
            let url = parent.appendingPathComponent(name)
            if let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                now.timeIntervalSince(modified) >= age
            { try? io.remove(url) }
        }
    }
}
