import FountainCore
import Foundation

/// Why a name typed for a new script or collection is refused (plan step 4).
public enum ProjectNameError: Error, Equatable, Sendable {
    case empty
    /// A character or shape that cannot be a file name, or that the project would not see (see `ProjectNaming`).
    case invalid
    /// A file or folder of that name is already there.
    case exists

    public var message: String {
        switch self {
        case .empty: return Loc.string("project.name.empty")
        case .invalid: return Loc.string("project.name.invalid")
        case .exists: return Loc.string("project.name.exists")
        }
    }
}

/// The rules for the names of a new script and a new collection: pure decisions over the typed text and the names
/// already in the folder (the caller lists them; a refusal is also made again by the disk when the file appears in
/// between: creation never overwrites).
public enum ProjectNaming {
    /// The file name (without `.fountain`) of a new script, or why it is refused. `existing`: the entries of the target
    /// folder (names with extension). A typed `.fountain` ending is dropped (the extension is ours). Comparison with
    /// `existing` ignores case and the composed / decomposed spelling of accents (the volume is usually case-insensitive).
    public static func scriptName(_ typed: String, existing: [String]) -> Result<String, ProjectNameError> {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".fountain") { name = String(name.dropLast(".fountain".count)).trimmingCharacters(in: .whitespaces) }
        guard !name.isEmpty else { return .failure(.empty) }
        let file = name + ".fountain"
        guard isContainedFileName(file), !name.contains(":"), !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { return .failure(.invalid) }
        return contains(existing, file) ? .failure(.exists) : .success(name)
    }

    /// The folder name of a new collection, or why it is refused. A collection is the first folder below the project
    /// root (Core `isCollectionFolderName`); a name the membership rules would hide (`*.fountainstudio`,
    /// `*.fountainproject`) is refused, so the new collection is always seen by the project. `existing`: the entries of
    /// the project root.
    public static func collectionName(_ typed: String, existing: [String]) -> Result<String, ProjectNameError> {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.empty) }
        let lower = name.lowercased()
        guard isCollectionFolderName(name), !name.contains(":"), !name.contains("\\"),
            !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
            !lower.hasSuffix(".fountainstudio"), !lower.hasSuffix(".fountainproject")
        else { return .failure(.invalid) }
        return contains(existing, name) ? .failure(.exists) : .success(name)
    }

    private static func contains(_ names: [String], _ candidate: String) -> Bool {
        let key = candidate.precomposedStringWithCanonicalMapping.lowercased()
        return names.contains { $0.precomposedStringWithCanonicalMapping.lowercased() == key }
    }
}
