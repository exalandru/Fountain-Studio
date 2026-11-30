import Foundation

// The versions of a script as a CATALOG: the index plus the `.fountain` files beside it (docs/FORMAT.md,
// "Damaged index and repair"). Pure rules of `src/main/files/snapshots.ts` (`inspectSnapshotCatalog`,
// `repairSnapshotIndex`, `createSnapshot`, `renameSnapshot`, `deleteSnapshot`); the Store reads and writes the
// files, this file decides. Nothing here touches the disk or the clock.

public enum VersionError: Error, Equatable, Sendable {
    /// 50 versions exist: the author decides what to delete (the Electron rule), nothing is dropped silently.
    case limitReached
    case notFound
    /// Repair refused (ambiguous files only) or could not be verified.
    case repairFailed
    /// The index is damaged: version changes wait for the repair.
    case indexDamaged
    /// The version is the locked draft of the production revision.
    case lockedBaseline
}

/// A `.fountain` file of `versions/` with its text (what repair measures).
public struct VersionFileRecord: Sendable, Equatable {
    public var name: String
    public var text: String
    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }
}

public enum VersionIssue: Equatable, Sendable {
    case indexMissing
    case indexUnreadable
    case indexInvalidSchema
    case indexNewerFormat(Int)
    case entryMissingFile(id: String, file: String)
    case orphanRecoverable(id: String, file: String)
    case orphanUnknown(file: String)
    case metadataMismatch(id: String, file: String)
    case duplicateId(id: String, file: String)
    case unparseableFilename(id: String, file: String)
}

public enum VersionCatalogStatus: Equatable, Sendable {
    /// Index present, parseable, consistent enough to trust.
    case ok
    /// Files or a damaged index exist: an explicit repair can rebuild a demonstrable index; `versions` lists the
    /// recoverable ones for display without writing.
    case repairable
    /// Damage with nothing safely demonstrable to list (files are never deleted).
    case error
}

public struct VersionCatalog: Equatable, Sendable {
    public var status: VersionCatalogStatus
    public var versions: [VersionEntry]
    public var issues: [VersionIssue]

    public init(status: VersionCatalogStatus, versions: [VersionEntry], issues: [VersionIssue]) {
        self.status = status
        self.versions = versions
        self.issues = issues
    }
}

/// `lineCountOf`: 0 for an empty text, else the number of `\n` plus one (a `\r\n` counts once).
public func versionLineCount(_ text: String) -> Int {
    text.isEmpty ? 0 : text.utf8.reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
}

/// What a version costs to list: measured from the text itself (never invented).
public func versionStats(of text: String) -> VersionStats {
    VersionStats(
        bytes: Double(text.utf8.count), lines: Double(versionLineCount(text)),
        scenes: Double(parseScreenplay(text).scenes.count))
}

private func isVersionFile(_ name: String) -> Bool { name.hasSuffix(".fountain") && !name.hasPrefix(".") }

private func byNewest(_ l: VersionEntry, _ r: VersionEntry) -> Bool {
    if l.date != r.date { return l.date > r.date }
    return jsLocaleCompare(l.id, r.id) < 0
}

/// A recoverable entry from a file whose NAME proves its identity (`parse(fileName:)`), with the stats measured
/// from the file's text.
private func recovered(_ file: VersionFileRecord, naming: VersionNaming) -> VersionEntry? {
    guard let parsed = naming.parse(fileName: file.name) else { return nil }
    return VersionEntry(id: parsed.id, name: parsed.name, date: parsed.createdAt, file: file.name, stats: versionStats(of: file.text))
}

/// `inspectSnapshotCatalog`. `indexText` is nil when `index.json` does not exist. `files` is every entry of
/// `versions/` that ends in `.fountain` (other names are ignored), `directoryExists` false when there is no folder.
public func inspectVersionCatalog(
    indexText: String?, files: [VersionFileRecord], directoryExists: Bool = true, naming: VersionNaming = VersionNaming()
) -> VersionCatalog {
    if !directoryExists { return VersionCatalog(status: .ok, versions: [], issues: []) }
    var issues: [VersionIssue] = []
    let fountain = files.filter { isVersionFile($0.name) }.sorted { $0.name.utf16.lexicographicallyPrecedes($1.name.utf16) }

    var indexEntries: [VersionEntry]?
    if let indexText {
        do {
            indexEntries = try VersionsIndex(decoding: indexText).versions
        } catch CompanionError.unreadable {
            issues.append(.indexUnreadable)
        } catch CompanionError.newerFormat(let n) {
            return VersionCatalog(status: .error, versions: [], issues: [.indexNewerFormat(n)])
        } catch {
            issues.append(.indexInvalidSchema)
        }
    } else if !fountain.isEmpty {
        issues.append(.indexMissing)
    }

    var recoveredFiles: [(file: String, entry: VersionEntry)] = []
    var byId: [ExactString: [(file: String, entry: VersionEntry)]] = [:]
    for file in fountain {
        guard let entry = recovered(file, naming: naming) else {
            issues.append(.orphanUnknown(file: file.name))
            continue
        }
        recoveredFiles.append((file.name, entry))
        byId[ExactString(value: entry.id), default: []].append((file.name, entry))
    }
    var ambiguous = Set<ExactString>()
    for item in recoveredFiles {
        let key = ExactString(value: item.entry.id)
        if byId[key, default: []].count > 1 {
            ambiguous.insert(key)
            issues.append(.duplicateId(id: item.entry.id, file: item.file))
        }
    }
    let demonstrable = Array(
        recoveredFiles.filter { !ambiguous.contains(ExactString(value: $0.entry.id)) }.map(\.entry).sorted(by: byNewest).prefix(maxVersions))

    let fileNames = Set(fountain.map { ExactString(value: $0.name) })
    if let indexEntries {
        let indexed = Set(indexEntries.map { ExactString(value: $0.file) })
        for entry in indexEntries {
            if !fileNames.contains(ExactString(value: entry.file)) {
                issues.append(.entryMissingFile(id: entry.id, file: entry.file))
                continue
            }
            guard let found = recoveredFiles.first(where: { exactlyEqual($0.file, entry.file) }) else {
                issues.append(.unparseableFilename(id: entry.id, file: entry.file))
                continue
            }
            if found.entry.stats != entry.stats { issues.append(.metadataMismatch(id: entry.id, file: entry.file)) }
        }
        for item in recoveredFiles where !ambiguous.contains(ExactString(value: item.entry.id)) {
            if !indexed.contains(ExactString(value: item.file)) { issues.append(.orphanRecoverable(id: item.entry.id, file: item.file)) }
        }
    } else {
        for item in recoveredFiles where !ambiguous.contains(ExactString(value: item.entry.id)) {
            issues.append(.orphanRecoverable(id: item.entry.id, file: item.file))
        }
    }

    let indexDamaged = issues.contains { $0 == .indexMissing || $0 == .indexUnreadable || $0 == .indexInvalidSchema }
    let mustRepair = indexDamaged || issues.contains {
        switch $0 {
        case .orphanRecoverable, .duplicateId, .unparseableFilename: return true
        default: return false
        }
    }

    if !indexDamaged, let indexEntries {
        // Entries whose file is present, so a stale record cannot be clicked.
        let present = indexEntries.filter { fileNames.contains(ExactString(value: $0.file)) }
        if !mustRepair { return VersionCatalog(status: .ok, versions: present, issues: issues) }
        let known = Set(present.map { ExactString(value: $0.id) })
        let merged = (present + demonstrable.filter { !known.contains(ExactString(value: $0.id)) }).sorted(by: byNewest)
        return VersionCatalog(status: .repairable, versions: Array(merged.prefix(maxVersions)), issues: issues)
    }
    if !demonstrable.isEmpty { return VersionCatalog(status: .repairable, versions: demonstrable, issues: issues) }
    if indexDamaged || !issues.isEmpty { return VersionCatalog(status: .error, versions: [], issues: issues) }
    return VersionCatalog(status: .ok, versions: [], issues: [])
}

/// The index `repair` writes: only files whose name proves an identity and whose id is unique, newest first, at
/// most 50, stats measured from the file. Ids are never invented, unknown files are never adopted. When nothing is
/// recoverable but identity-proving files exist (all ambiguous) the repair fails rather than write an empty history.
public func repairedVersionsIndex(files: [VersionFileRecord], naming: VersionNaming = VersionNaming()) throws -> VersionsIndex {
    let fountain = files.filter { isVersionFile($0.name) }.sorted { $0.name.utf16.lexicographicallyPrecedes($1.name.utf16) }
    var all: [VersionEntry] = []
    var counts: [ExactString: Int] = [:]
    for file in fountain {
        guard let entry = recovered(file, naming: naming) else { continue }
        all.append(entry)
        counts[ExactString(value: entry.id), default: 0] += 1
    }
    let unique = all.filter { counts[ExactString(value: $0.id)] == 1 }.sorted(by: byNewest)
    if unique.isEmpty && !counts.isEmpty { throw VersionError.repairFailed }
    return VersionsIndex(versions: Array(unique.prefix(maxVersions)))
}

// MARK: Take, rename, delete

/// A new version at the front of the list. `id` and `now` are parameters (never read from the clock).
public func planTakeVersion(
    _ index: VersionsIndex, name: String, text: String, id: String, now: Double, defaultName: String = "Untitled version",
    naming: VersionNaming = VersionNaming()
) throws -> (index: VersionsIndex, entry: VersionEntry) {
    if index.versions.count >= maxVersions { throw VersionError.limitReached }
    let clean = sanitizeVersionName(.string(name), fallback: defaultName)
    let date = max(1, now.rounded(.down))
    let entry = VersionEntry(
        id: id, name: clean, date: date, file: naming.fileName(id: id, name: clean, createdAt: date), stats: versionStats(of: text))
    var next = index
    next.versions.insert(entry, at: 0)
    return (next, entry)
}

/// A renamed version. The file name embeds the slug, so a rename moves the file (`from` -> `to`; equal when the
/// slug did not change).
public func planRenameVersion(_ index: VersionsIndex, id: String, name: String, naming: VersionNaming = VersionNaming()) throws
    -> (index: VersionsIndex, from: String, to: String)
{
    guard let i = index.versions.firstIndex(where: { exactlyEqual($0.id, id) }) else { throw VersionError.notFound }
    var next = index
    let old = next.versions[i]
    next.versions[i].name = sanitizeVersionName(.string(name), fallback: old.name)
    next.versions[i].file = naming.fileName(id: old.id, name: next.versions[i].name, createdAt: old.date)
    return (next, old.file, next.versions[i].file)
}

public func planDeleteVersion(_ index: VersionsIndex, id: String) throws -> (index: VersionsIndex, file: String) {
    guard let i = index.versions.firstIndex(where: { exactlyEqual($0.id, id) }) else { throw VersionError.notFound }
    var next = index
    let removed = next.versions.remove(at: i)
    return (next, removed.file)
}
