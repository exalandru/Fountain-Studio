import FountainCore
import Foundation

// The `<script>.fountainstudio/` folder on disk (docs/FORMAT.md). Reads and writes go through the Core
// models (unknown fields kept, values sanitised) and `AtomicFile` (invariant I3).

public struct CompanionLayout: Sendable, Equatable {
    public let script: URL
    public init(script: URL) { self.script = script }

    public var folder: URL {
        script.deletingLastPathComponent()
            .appendingPathComponent(script.deletingPathExtension().lastPathComponent + ".fountainstudio", isDirectory: true)
    }
    /// `script.json` (companion format 2).
    public var scriptFile: URL { folder.appendingPathComponent("script.json") }
    /// `project.json` of companion format 1: read when `script.json` is absent, removed by the write that
    /// writes `script.json` (D-G, FORMAT.md).
    public var legacyProjectFile: URL { folder.appendingPathComponent("project.json") }
    public var bibleFile: URL { folder.appendingPathComponent("bible.json") }
    public var bibleFolder: URL { folder.appendingPathComponent("bible", isDirectory: true) }
    public var versionsFolder: URL { folder.appendingPathComponent("versions", isDirectory: true) }
    public var versionsIndexFile: URL { versionsFolder.appendingPathComponent("index.json") }
    public var backupsFolder: URL { folder.appendingPathComponent("backups", isDirectory: true) }

    public func url(of file: CompanionFile) -> URL {
        switch file {
        case .script: return scriptFile
        case .bible: return bibleFile
        case .versionsIndex: return versionsIndexFile
        }
    }
}

public enum CompanionFile: String, Sendable, CaseIterable {
    case script = "script.json"
    case bible = "bible.json"
    case versionsIndex = "versions/index.json"
}

/// What loading one JSON file found.
public enum CompanionHealth: Equatable, Sendable {
    case absent
    case ok
    /// Not JSON / not an object / no `format` / (index) no `versions` list. The bytes stay on disk; the
    /// first write over them keeps a copy in `<file>.damaged`.
    case damaged(CompanionError)
    /// Written by a newer major version: the whole project is read-only (FORMAT.md, invariant I6).
    case newer(Int)
}

public enum CompanionStoreError: Error, Equatable, Sendable {
    /// A write was asked on a project of a newer format.
    case readOnly(format: Int)
    /// `versions/index.json` is damaged: it is repaired explicitly (Step 8), never overwritten here.
    case damagedVersionsIndex
    case imageTooLarge(name: String, bytes: Int)
    case invalidPath(String)
}

/// The three JSON companions as loaded, with what was found on disk. `project` is the script's state (the
/// type is `ScriptFile`; the property keeps its name, it is the script's own project-level view state).
public struct CompanionSet: Equatable, Sendable {
    public var project = ScriptFile()
    public var bible = BibleFile()
    public var versions = VersionsIndex()
    public var health: [CompanionFile: CompanionHealth] = [:]

    public init() {}

    public func health(_ file: CompanionFile) -> CompanionHealth { health[file] ?? .absent }

    /// The newer format found in any file, if any: the project is then read-only.
    public var newerFormat: Int? {
        for file in CompanionFile.allCases { if case .newer(let n) = health(file) { return n } }
        return nil
    }
    public var isReadOnly: Bool { newerFormat != nil }
}

/// Which JSON files hold changes not yet on disk.
public struct CompanionDirty: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let project = CompanionDirty(rawValue: 1)
    public static let bible = CompanionDirty(rawValue: 2)
    public static let versions = CompanionDirty(rawValue: 4)
    /// `bible.json` is REMOVED (not rewritten): what the migration into a project does once the project holds the
    /// bible (companion format 2: no bible beside a script). Not part of `all`.
    public static let bibleRemoved = CompanionDirty(rawValue: 8)
    public static let all: CompanionDirty = [.project, .bible, .versions]
}

/// Plain files written with the JSON (portraits, version texts) and files removed once nothing references
/// them. Paths are relative to the companion folder and limited to `bible/` and `versions/`.
public struct CompanionFileChanges: Sendable, Equatable {
    public var writes: [(path: String, data: Data)] = []
    public var removals: [String] = []
    public init() {}
    public var isEmpty: Bool { writes.isEmpty && removals.isEmpty }
    public static func == (a: Self, b: Self) -> Bool {
        a.removals == b.removals && a.writes.count == b.writes.count
            && zip(a.writes, b.writes).allSatisfy { $0.path == $1.path && $0.data == $1.data }
    }
}

/// The bytes of the JSON files: what the document compares to see an external edit. The script state has two
/// possible names (`script.json`, and `project.json` of format 1): an external edit of either is detected.
public struct CompanionFingerprint: Equatable, Sendable {
    public var script: Data?
    public var legacyScript: Data?
    public var bible: Data?
    public var versionsIndex: Data?
    public init(script: Data? = nil, legacyScript: Data? = nil, bible: Data? = nil, versionsIndex: Data? = nil) {
        self.script = script; self.legacyScript = legacyScript; self.bible = bible; self.versionsIndex = versionsIndex
    }
}

public enum CompanionStore {
    /// The Electron build refused portraits over this size.
    public static let maxImageBytes = 2_000_000

    // MARK: Read

    public static func fingerprint(_ layout: CompanionLayout) -> CompanionFingerprint {
        CompanionFingerprint(
            script: try? Data(contentsOf: layout.scriptFile), legacyScript: try? Data(contentsOf: layout.legacyProjectFile),
            bible: try? Data(contentsOf: layout.bibleFile),
            versionsIndex: try? Data(contentsOf: layout.versionsIndexFile))
    }

    /// Reads the folder. Never throws: a file that cannot be used reads as its default and says why in
    /// `health`; nothing is written.
    public static func load(_ layout: CompanionLayout) -> (set: CompanionSet, fingerprint: CompanionFingerprint) {
        let fp = fingerprint(layout)
        var set = CompanionSet()
        func decode<T>(_ file: CompanionFile, _ data: Data?, _ make: (String) throws -> T) -> T? {
            guard let data else { return nil }
            guard let text = String(data: data, encoding: .utf8) else {
                set.health[file] = .damaged(.unreadable)
                return nil
            }
            do {
                let value = try make(text)
                set.health[file] = .ok
                return value
            } catch CompanionError.newerFormat(let n) {
                set.health[file] = .newer(n)
            } catch let error as CompanionError {
                set.health[file] = .damaged(error)
            } catch {
                set.health[file] = .damaged(.unreadable)
            }
            return nil
        }
        // Script state: `script.json` wins when it exists; else `project.json` (format 1) is read. A legacy file
        // of a newer major makes the folder read-only even beside a `script.json`: it is never removed unseen.
        if let v = decode(.script, fp.script ?? fp.legacyScript, { try ScriptFile(decoding: $0) }) { set.project = v }
        if fp.script != nil, let legacy = fp.legacyScript, let text = String(data: legacy, encoding: .utf8),
            let json = try? JSONValue.parse(text), let n = json.objectValue?["format"]?.numberValue,
            n.isFinite, n > Double(companionFormatVersion)
        {
            set.health[.script] = .newer(n >= Double(Int.max) ? Int.max : Int(n))
        }
        if let v = decode(.bible, fp.bible, { try BibleFile(decoding: $0) }) { set.bible = v }
        if let v = decode(.versionsIndex, fp.versionsIndex, { try VersionsIndex(decoding: $0) }) { set.versions = v }
        return (set, fp)
    }

    // MARK: Write

    /// Writes what changed, in an order that keeps every reference valid at every instant: plain files
    /// (portraits, version texts) first, then `versions/index.json`, `bible.json`, `script.json` (the
    /// revision lock points at a version, a sheet at its portrait), then removals; the removal of a
    /// format 1 `project.json` comes last of all (it is the same step as writing `script.json`: killed
    /// between the two, both exist and `script.json` wins). A failure (or a kill)
    /// between two steps leaves each file complete (the old one or the new one) and no reference to
    /// something that is not on disk. Lazy: a file that does not exist and holds only the default is not
    /// created; the folder itself is created by the first write.
    @discardableResult
    public static func write(
        _ set: CompanionSet, dirty: CompanionDirty, changes: CompanionFileChanges = CompanionFileChanges(),
        to layout: CompanionLayout, io: StoreIO
    ) throws -> CompanionSet {
        if let n = set.newerFormat { throw CompanionStoreError.readOnly(format: n) }
        var set = set
        for change in changes.writes { try checkPath(change.path); if change.path.hasPrefix("bible/"), change.data.count > maxImageBytes {
            throw CompanionStoreError.imageTooLarge(name: change.path, bytes: change.data.count) } }
        for path in changes.removals { try checkPath(path) }
        if dirty.contains(.versions), case .damaged = set.health(.versionsIndex) { throw CompanionStoreError.damagedVersionsIndex }

        for change in changes.writes {
            try AtomicFile.write(change.data, to: layout.folder.appendingPathComponent(change.path), io: io)
        }
        func put(_ file: CompanionFile, _ isDefault: Bool, _ text: () -> String) throws {
            let url = layout.url(of: file)
            switch set.health(file) {
            case .absent where isDefault: return
            case .damaged:
                // Keep what could not be read, once, before replacing it (the file that was read: a damaged
                // format 1 `project.json` is kept as `project.json.damaged`).
                let source = file == .script && !io.exists(url) ? layout.legacyProjectFile : url
                let kept = source.appendingPathExtension("damaged")
                if !io.exists(kept), let bytes = try? Data(contentsOf: source) { try AtomicFile.write(bytes, to: kept, io: io) }
            default: break
            }
            try AtomicFile.write(Data(text().utf8), to: url, io: io)
            set.health[file] = .ok
        }
        // Dropping a version while the old project still locks on it would leave a dangling lock after a
        // crash: the index first only GAINS entries (old + new), the final index (without the dropped
        // ones) is written after the project that no longer refers to them.
        var finalIndex: VersionsIndex?
        if dirty.contains(.versions),
            let data = try? Data(contentsOf: layout.versionsIndexFile), let text = String(data: data, encoding: .utf8),
            let onDisk = try? VersionsIndex(decoding: text)
        {
            let kept = Set(set.versions.versions.map(\.id))
            let dropped = onDisk.versions.filter { !kept.contains($0.id) }
            if !dropped.isEmpty {
                var union = set.versions
                union.versions = (set.versions.versions + dropped).enumerated()
                    .sorted { $0.element.date != $1.element.date ? $0.element.date > $1.element.date : $0.offset < $1.offset }
                    .map(\.element)
                finalIndex = set.versions
                set.versions = union
            }
        }
        if dirty.contains(.versions) { try put(.versionsIndex, set.versions == VersionsIndex()) { set.versions.encoded() } }
        if dirty.contains(.bible) { try put(.bible, set.bible == BibleFile()) { set.bible.canonicallyOrdered().encoded() } }
        var removeLegacy = false
        if dirty.contains(.project) {
            try put(.script, set.project == ScriptFile()) { set.project.encoded() }
            removeLegacy = io.exists(layout.scriptFile)
        }
        if let finalIndex {
            set.versions = finalIndex
            try put(.versionsIndex, false) { finalIndex.encoded() }
        }
        for path in changes.removals { try io.remove(layout.folder.appendingPathComponent(path)) }
        if removeLegacy, io.exists(layout.legacyProjectFile) { try io.remove(layout.legacyProjectFile) }
        if dirty.contains(.bibleRemoved) {
            // The portraits went first (above): a kill between the two leaves a bible naming a missing picture, which
            // a re-run of the migration reads as "no picture", never a picture without its sheet in the project.
            try io.remove(layout.bibleFile)
            set.bible = BibleFile()
            set.health[.bible] = nil
            let left = (try? FileManager.default.contentsOfDirectory(atPath: layout.bibleFolder.path)) ?? []
            if left.isEmpty, io.exists(layout.bibleFolder) { try io.remove(layout.bibleFolder) }
        }
        return set
    }

    /// The portraits a bible names (the files its migration removes with it).
    public static func portraitPaths(of bible: BibleFile) -> [String] {
        var seen = Set<String>()
        return bible.entries.compactMap { $0.image }.filter { isContainedFileName($0) && seen.insert($0).inserted }.map { "bible/" + $0 }
    }

    /// Removes the companion's own bible (migration into a project, plan step 3b): the portraits the bible names,
    /// then `bible.json`, then an empty `bible/` folder; `script.json`, `versions/` and `backups/` are untouched.
    /// A companion of a newer format refuses (read-only). Returns the set as it is afterwards.
    @discardableResult
    public static func removeBible(_ set: CompanionSet, from layout: CompanionLayout, io: StoreIO) throws -> CompanionSet {
        var changes = CompanionFileChanges()
        changes.removals = portraitPaths(of: set.bible)
        return try write(set, dirty: .bibleRemoved, changes: changes, to: layout, io: io)
    }

    /// A relative path inside `bible/` or `versions/`: no `..`, no leading dot, no absolute path.
    static func checkPath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts[0] == "bible" || parts[0] == "versions",
            isContainedFileName(parts[1])
        else { throw CompanionStoreError.invalidPath(path) }
    }

    // MARK: Housekeeping

    /// Removes temporaries a killed save left (older than `age` seconds, so a write in progress is safe).
    public static func sweepTemporaries(_ layout: CompanionLayout, age: TimeInterval = 60, now: Date = Date(), io: StoreIO) {
        let fm = FileManager.default
        for dir in [layout.folder, layout.bibleFolder, layout.versionsFolder, layout.backupsFolder] {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names where AtomicFile.isTemporary(name) || name == BackupChain.partialName {
                let url = dir.appendingPathComponent(name)
                let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                if let modified, now.timeIntervalSince(modified) >= age { try? io.remove(url) }
            }
        }
    }
}
