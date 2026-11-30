import FountainCore
import Foundation

/// The disk side of the versions catalog (docs/FORMAT.md, "Damaged index and repair"): reads `versions/` for the
/// pure rules of `FountainCore/VersionCatalog.swift` and performs the explicit repair. Version files themselves are
/// written, renamed and removed through the document's companion door (`CompanionStore.write`), never here; repair is
/// the one place that writes `versions/index.json` outside it, because a damaged index is by definition not loadable.
public enum VersionStore {
    /// `inspectSnapshotCatalog`: reads, never writes.
    public static func inspect(_ layout: CompanionLayout, naming: VersionNaming = VersionNaming()) -> VersionCatalog {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: layout.versionsFolder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return inspectVersionCatalog(indexText: nil, files: [], directoryExists: false, naming: naming)
        }
        return inspectVersionCatalog(indexText: indexText(layout), files: records(layout), directoryExists: true, naming: naming)
    }

    static func indexText(_ layout: CompanionLayout) -> String? {
        (try? Data(contentsOf: layout.versionsIndexFile)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Every `.fountain` file of `versions/` with its text.
    static func records(_ layout: CompanionLayout) -> [VersionFileRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: layout.versionsFolder.path)) ?? []
        return names.filter { $0.hasSuffix(".fountain") && !$0.hasPrefix(".") }.compactMap { name in
            guard let data = try? Data(contentsOf: layout.versionsFolder.appendingPathComponent(name)) else { return nil }
            return VersionFileRecord(name: name, text: decodeFountainText(data))
        }
    }

    /// The text of a version file (nil when the file is missing or the name is not contained in `versions/`).
    public static func text(of file: String, in layout: CompanionLayout) -> String? {
        guard isContainedFileName(file), let data = try? Data(contentsOf: layout.versionsFolder.appendingPathComponent(file)) else { return nil }
        return decodeFountainText(data)
    }

    /// `repairSnapshotIndex`: rebuilds `index.json` from the files whose names prove an identity. The previous index's
    /// bytes are kept once in `index.json.damaged` (never overwritten by a later repair); the new index is read back and
    /// compared, and on any failure the previous bytes are put back. Throws `VersionError.repairFailed` when nothing
    /// demonstrable exists but files do (nothing is written then).
    @discardableResult
    public static func repair(_ layout: CompanionLayout, io: StoreIO, naming: VersionNaming = VersionNaming()) throws -> VersionCatalog {
        let before = inspect(layout, naming: naming)
        if before.status == .ok && before.issues.isEmpty { return before }
        if before.issues.contains(where: { if case .indexNewerFormat = $0 { return true } else { return false } }) { throw VersionError.repairFailed }

        let rebuilt = try repairedVersionsIndex(files: records(layout), naming: naming)
        let url = layout.versionsIndexFile
        let previous = try? Data(contentsOf: url)
        if let previous {
            let kept = url.appendingPathExtension("damaged")
            if !io.exists(kept) { try AtomicFile.write(previous, to: kept, io: io) }
        }
        do {
            try AtomicFile.write(Data(rebuilt.encoded().utf8), to: url, io: io)
            let written = try VersionsIndex(decoding: String(decoding: try Data(contentsOf: url), as: UTF8.self))
            guard written.versions.map(\.id) == rebuilt.versions.map(\.id) else { throw VersionError.repairFailed }
        } catch {
            if let previous { try? AtomicFile.write(previous, to: url, io: io) }
            throw (error as? VersionError) ?? VersionError.repairFailed
        }
        return inspect(layout, naming: naming)
    }
}
