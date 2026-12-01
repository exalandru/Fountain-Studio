import FountainCore
import Foundation

// The `<Name>.fountainproject/` folder on disk (docs/FORMAT.md, "Project folder (format 1)"). A mirror of
// `CompanionStore`: reads and writes go through the Core models (unknown fields kept, values sanitised) and
// `AtomicFile` (invariant I3). No session object, no UI: those are plan step 3.

public struct ProjectLayout: Sendable, Equatable {
    /// The project's root: the folder that CONTAINS `<folderName>` (and the scripts, below it).
    public let root: URL
    /// `<Name>.fountainproject`.
    public let folderName: String
    public init(root: URL, folderName: String) {
        self.root = root
        self.folderName = folderName
    }

    public var folder: URL { root.appendingPathComponent(folderName, isDirectory: true) }
    public var manifestFile: URL { folder.appendingPathComponent("manifest.json") }
    public var bibleFile: URL { folder.appendingPathComponent("bible.json") }
    public var bibleFolder: URL { folder.appendingPathComponent("bible", isDirectory: true) }
    public var worldFile: URL { folder.appendingPathComponent("world.json") }
    public var canonFile: URL { folder.appendingPathComponent("canon.json") }
    public var ideasFile: URL { folder.appendingPathComponent("ideas.json") }
    public var moodsFolder: URL { folder.appendingPathComponent("moods", isDirectory: true) }

    public func url(of file: ProjectFileKind) -> URL {
        switch file {
        case .manifest: return manifestFile
        case .bible: return bibleFile
        case .world: return worldFile
        case .canon: return canonFile
        case .ideas: return ideasFile
        }
    }
}

public enum ProjectFileKind: String, Sendable, CaseIterable {
    case manifest = "manifest.json"
    case bible = "bible.json"
    case world = "world.json"
    case canon = "canon.json"
    case ideas = "ideas.json"
}

public enum ProjectStoreError: Error, Equatable, Sendable {
    /// A write was asked on a project with a file of a newer format.
    case readOnly(format: Int)
    case imageTooLarge(name: String, bytes: Int)
    case invalidPath(String)
    /// `create`: not a valid folder name (empty after trimming, a `/`, a leading dot, too long...).
    case invalidName(String)
    /// `create`: the folder already holds a `*.fountainproject` (one project per folder, I-P1); carries its name.
    case projectExists(String)
}

/// The five JSON files of a project as loaded, with what was found on disk.
public struct ProjectSet: Equatable, Sendable {
    public var manifest = ManifestFile()
    public var bible = BibleFile()
    public var world = WorldFile()
    public var canon = CanonFile()
    public var ideas = IdeasFile()
    public var health: [ProjectFileKind: CompanionHealth] = [:]

    public init() {}

    public func health(_ file: ProjectFileKind) -> CompanionHealth { health[file] ?? .absent }

    /// The newer format found in any file, if any: the whole project is then read-only.
    public var newerFormat: Int? {
        for file in ProjectFileKind.allCases { if case .newer(let n) = health(file) { return n } }
        return nil
    }
    public var isReadOnly: Bool { newerFormat != nil }
}

/// Which JSON files hold changes not yet on disk.
public struct ProjectDirty: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let manifest = ProjectDirty(rawValue: 1)
    public static let bible = ProjectDirty(rawValue: 2)
    public static let world = ProjectDirty(rawValue: 4)
    public static let canon = ProjectDirty(rawValue: 8)
    public static let ideas = ProjectDirty(rawValue: 16)
    public static let all: ProjectDirty = [.manifest, .bible, .world, .canon, .ideas]
}

/// Plain files written with the JSON (portraits, mood images) and files removed once nothing references
/// them. Paths are relative to the project folder: `bible/<name>` or `moods/<name>`.
public struct ProjectFileChanges: Sendable, Equatable {
    public var writes: [(path: String, data: Data)] = []
    public var removals: [String] = []
    public init() {}
    public var isEmpty: Bool { writes.isEmpty && removals.isEmpty }
    public static func == (a: Self, b: Self) -> Bool {
        a.removals == b.removals && a.writes.count == b.writes.count
            && zip(a.writes, b.writes).allSatisfy { $0.path == $1.path && $0.data == $1.data }
    }
}

/// The bytes of the five JSON files: what a session compares to see an external edit.
public struct ProjectFingerprint: Equatable, Sendable {
    public var manifest: Data?
    public var bible: Data?
    public var world: Data?
    public var canon: Data?
    public var ideas: Data?
    public init(manifest: Data? = nil, bible: Data? = nil, world: Data? = nil, canon: Data? = nil, ideas: Data? = nil) {
        self.manifest = manifest; self.bible = bible; self.world = world; self.canon = canon; self.ideas = ideas
    }
}

public enum ProjectStore {
    /// Same cap as the companion's portraits (the Electron build's).
    public static let maxImageBytes = CompanionStore.maxImageBytes

    // MARK: Read

    public static func fingerprint(_ layout: ProjectLayout) -> ProjectFingerprint {
        func read(_ url: URL) -> Data? { try? Data(contentsOf: url) }
        return ProjectFingerprint(
            manifest: read(layout.manifestFile), bible: read(layout.bibleFile), world: read(layout.worldFile),
            canon: read(layout.canonFile), ideas: read(layout.ideasFile))
    }

    /// Reads the folder. Never throws: a file that cannot be used reads as its default and says why in
    /// `health`; nothing is written.
    public static func load(_ layout: ProjectLayout) -> (set: ProjectSet, fingerprint: ProjectFingerprint) {
        let fp = fingerprint(layout)
        var set = ProjectSet()
        func decode<T>(_ file: ProjectFileKind, _ data: Data?, _ make: (String) throws -> T) -> T? {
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
        if let v = decode(.manifest, fp.manifest, { try ManifestFile(decoding: $0) }) { set.manifest = v }
        if let v = decode(.bible, fp.bible, { try BibleFile(decoding: $0) }) { set.bible = v }
        if let v = decode(.world, fp.world, { try WorldFile(decoding: $0) }) { set.world = v }
        if let v = decode(.canon, fp.canon, { try CanonFile(decoding: $0) }) { set.canon = v }
        if let v = decode(.ideas, fp.ideas, { try IdeasFile(decoding: $0) }) { set.ideas = v }
        return (set, fp)
    }

    // MARK: Write

    /// Writes what changed, in an order that keeps every reference valid at every instant: plain files
    /// (portraits, mood images) first, then `world.json`, `canon.json`, `ideas.json`, `bible.json`,
    /// `manifest.json`, then removals. A failure (or a kill) between two steps leaves each file complete
    /// (the old one or the new one) and no portrait / mood reference to something that is not on disk.
    /// Lazy: a file that does not exist and holds only the default is not created; the folder itself is
    /// created by the first write (use `create` for a new project).
    @discardableResult
    public static func write(
        _ set: ProjectSet, dirty: ProjectDirty, changes: ProjectFileChanges = ProjectFileChanges(),
        to layout: ProjectLayout, io: StoreIO, now: Date = Date()
    ) throws -> ProjectSet {
        if let n = set.newerFormat { throw ProjectStoreError.readOnly(format: n) }
        var set = set
        for change in changes.writes {
            try checkPath(change.path)
            if change.data.count > maxImageBytes {
                throw ProjectStoreError.imageTooLarge(name: change.path, bytes: change.data.count)
            }
        }
        for path in changes.removals { try checkPath(path) }

        sweepTemporaries(layout, now: now, io: io)
        for change in changes.writes {
            try AtomicFile.write(change.data, to: layout.folder.appendingPathComponent(change.path), io: io)
        }
        func put(_ file: ProjectFileKind, _ isDefault: Bool, _ text: () -> String) throws {
            let url = layout.url(of: file)
            switch set.health(file) {
            case .absent where isDefault: return
            case .damaged:
                // Keep what could not be read, once, before replacing it.
                let kept = url.appendingPathExtension("damaged")
                if !io.exists(kept), let bytes = try? Data(contentsOf: url) { try AtomicFile.write(bytes, to: kept, io: io) }
            default: break
            }
            try AtomicFile.write(Data(text().utf8), to: url, io: io)
            set.health[file] = .ok
        }
        // The sheets first: world, canon and ideas name sheet ids, so a new sheet is on disk before them.
        if dirty.contains(.bible) { try put(.bible, set.bible == BibleFile()) { set.bible.canonicallyOrdered().encoded() } }
        if dirty.contains(.world) { try put(.world, set.world == WorldFile()) { set.world.encoded() } }
        if dirty.contains(.canon) { try put(.canon, set.canon == CanonFile()) { set.canon.encoded() } }
        if dirty.contains(.ideas) { try put(.ideas, set.ideas == IdeasFile()) { set.ideas.encoded() } }
        if dirty.contains(.manifest) { try put(.manifest, set.manifest == ManifestFile()) { set.manifest.encoded() } }
        for path in changes.removals { try io.remove(layout.folder.appendingPathComponent(path)) }
        return set
    }

    /// `bible/<name>` (a plain file name) or `moods/<name>` (a mood image name): no `..`, no leading dot,
    /// no absolute path.
    static func checkPath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { throw ProjectStoreError.invalidPath(path) }
        switch parts[0] {
        case "bible" where isContainedFileName(parts[1]): return
        case "moods" where isMoodImageName(parts[1]): return
        default: throw ProjectStoreError.invalidPath(path)
        }
    }

    // MARK: Create

    /// The rule `create` applies to a name (trimmed: not empty, a valid folder name with and without the extension).
    /// The creation sheet shows it before the author presses Create.
    public static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && isCollectionFolderName(trimmed) && isCollectionFolderName(trimmed + ".fountainproject")
    }

    /// Creates `<name>.fountainproject/` in `folder`, holding a `manifest.json` with that name. The folder is
    /// built under a hidden temporary sibling (`.<id>.creating`) and renamed into place: a failed or killed
    /// create leaves no half project (at worst a hidden staging folder, swept by the next create). Refuses a
    /// folder that already holds a `*.fountainproject` (I-P1) and a name that is not a valid folder name.
    /// The name is trimmed; the folder carries it as typed, the manifest as the Core rules sanitise it.
    @discardableResult
    public static func create(in folder: URL, name: String, io: StoreIO, now: Date = Date()) throws -> ProjectLayout {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderName = trimmed + ".fountainproject"
        guard isValidName(name) else { throw ProjectStoreError.invalidName(name) }
        let fm = FileManager.default
        let children = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        if let existing = children.first(where: { $0.lowercased().hasSuffix(".fountainproject") }) {
            throw ProjectStoreError.projectExists(existing)
        }
        for child in children where child.hasPrefix(".") && child.hasSuffix(".creating") {
            let url = folder.appendingPathComponent(child)
            if let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                now.timeIntervalSince(modified) >= temporaryAge
            { try? io.remove(url) }
        }
        let layout = ProjectLayout(root: folder, folderName: folderName)
        let staging = folder.appendingPathComponent(".\(UUID().uuidString.prefix(8)).creating", isDirectory: true)
        let manifest = ManifestFile(name: trimmed)
        let sanitised = (try? ManifestFile(decoding: manifest.encoded())) ?? manifest
        do {
            try io.createDirectory(staging)
            try AtomicFile.write(Data(sanitised.encoded().utf8), to: staging.appendingPathComponent("manifest.json"), io: io)
            try io.rename(staging, layout.folder)
        } catch {
            try? io.remove(staging)
            throw error
        }
        try? io.syncDirectory(folder)
        return layout
    }

    // MARK: Housekeeping

    /// A temporary this old is a killed write's, not one in progress.
    public static let temporaryAge: TimeInterval = 60

    /// Removes temporaries a killed write left (older than 60 s, so a write in progress is safe).
    public static func sweepTemporaries(_ layout: ProjectLayout, now: Date = Date(), io: StoreIO) {
        let fm = FileManager.default
        for dir in [layout.folder, layout.bibleFolder, layout.moodsFolder] {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names where AtomicFile.isTemporary(name) {
                let url = dir.appendingPathComponent(name)
                let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                if let modified, now.timeIntervalSince(modified) >= temporaryAge { try? io.remove(url) }
            }
        }
    }
}
