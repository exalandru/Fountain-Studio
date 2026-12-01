import Foundation

// Which scripts belong to a project (plan I-P2) and which project a script belongs to (I-P1), as pure
// decisions over a listing the caller made. Nothing here touches the disk, and nothing follows a
// symlink: the caller lists, these rules decide.

/// One entry of a listing of the candidate root, relative to it.
public struct ProjectEntry: Equatable, Sendable {
    /// The path below the root, one name per component (never empty).
    public var components: [String]
    public var isDirectory: Bool
    public var isSymlink: Bool
    /// A bundle (an `.app`, a `.rtfd`…): a directory the Finder shows as a file.
    public var isPackage: Bool
    /// Hidden by the file system (flag); a name that starts with a dot is hidden in any case.
    public var isHidden: Bool

    public init(
        components: [String], isDirectory: Bool = false, isSymlink: Bool = false, isPackage: Bool = false,
        isHidden: Bool = false
    ) {
        self.components = components
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.isPackage = isPackage
        self.isHidden = isHidden
    }
}

/// A script of the project.
public struct ProjectMember: Equatable, Sendable {
    /// Path below the project folder, components joined by `/`.
    public var relativePath: String
    /// The first component when the script is inside a subfolder, nil at the root.
    public var collection: String?

    public init(relativePath: String, collection: String?) {
        self.relativePath = relativePath
        self.collection = collection
    }
}

/// Why an entry is not part of the project.
public enum ProjectExclusionReason: String, Equatable, Sendable, CaseIterable {
    /// A symlink (never followed).
    case symlink
    /// Hidden, or below a hidden folder.
    case hidden
    /// A package, or below one.
    case package
    /// Inside a `*.fountainstudio` folder (versions, backups).
    case companionFolder
    /// A `*.fountainproject` folder itself, or inside one.
    case projectFolder
    /// Inside a subfolder that holds a `*.fountainproject` of its own: that project owns it.
    case nestedProject
}

/// The topmost excluded entry of a subtree and why. Reported for symlinks, folders and `.fountain`
/// files (other excluded files are not worth a line).
public struct ProjectExclusion: Equatable, Sendable {
    public var path: String
    public var reason: ProjectExclusionReason

    public init(path: String, reason: ProjectExclusionReason) {
        self.path = path
        self.reason = reason
    }
}

public struct ProjectMembership: Equatable, Sendable {
    /// Sorted by collection (the root's scripts first, then `localizedStandardCompare`), then by file
    /// name (`localizedStandardCompare`), then by path.
    public var members: [ProjectMember]
    /// In listing order.
    public var excluded: [ProjectExclusion]

    public init(members: [ProjectMember] = [], excluded: [ProjectExclusion] = []) {
        self.members = members
        self.excluded = excluded
    }

    /// The decision of I-P2 over `entries`: the `.fountain` regular files of the tree, except what is
    /// inside a `*.fountainstudio` or `*.fountainproject` folder, hidden entries and everything below
    /// them, packages, symlinks, and the whole subtree of a subfolder that holds a `*.fountainproject`.
    /// Directories absent from the listing are judged by their name alone.
    public static func resolve(entries: [ProjectEntry]) -> ProjectMembership {
        let listed = entries.filter { !$0.components.isEmpty }
        var byPath: [[String]: ProjectEntry] = [:]
        var foldersWithProject = Set<[String]>()
        for entry in listed {
            byPath[entry.components] = entry
            if entry.isDirectory, !entry.isSymlink, hasSuffixIgnoringCase(entry.components.last!, ".fountainproject") {
                foldersWithProject.insert(Array(entry.components.dropLast()))
            }
        }

        func reason(of path: [String], isLast: Bool) -> ProjectExclusionReason? {
            let name = path.last!
            let entry = byPath[path]
            if entry?.isSymlink == true { return .symlink }
            if entry?.isHidden == true || name.hasPrefix(".") { return .hidden }
            if hasSuffixIgnoringCase(name, ".fountainstudio"), entry?.isDirectory ?? !isLast { return .companionFolder }
            if hasSuffixIgnoringCase(name, ".fountainproject"), entry?.isDirectory ?? !isLast { return .projectFolder }
            if entry?.isPackage == true { return .package }
            // A subfolder (never the root, which is the project) that holds a project of its own.
            if !isLast || entry?.isDirectory == true, foldersWithProject.contains(path) { return .nestedProject }
            return nil
        }

        var members: [ProjectMember] = []
        var excluded: [ProjectExclusion] = []
        var reported = Set<[String]>()
        for entry in listed {
            let components = entry.components
            var blocked: (path: [String], reason: ProjectExclusionReason)?
            for end in 1...components.count {
                let prefix = Array(components[0..<end])
                if let found = reason(of: prefix, isLast: end == components.count) {
                    blocked = (prefix, found)
                    break
                }
            }
            if let blocked {
                let isTop = blocked.path.count == components.count
                let worthAReport = !isTop || entry.isDirectory || entry.isSymlink
                    || hasSuffixIgnoringCase(components.last!, ".fountain")
                if worthAReport, reported.insert(blocked.path).inserted {
                    excluded.append(ProjectExclusion(path: blocked.path.joined(separator: "/"), reason: blocked.reason))
                }
                continue
            }
            guard !entry.isDirectory, components.last!.hasSuffix(".fountain"), components.last! != ".fountain" else {
                continue
            }
            members.append(
                ProjectMember(
                    relativePath: components.joined(separator: "/"), collection: components.count > 1 ? components[0] : nil))
        }

        members.sort { a, b in
            switch (a.collection, b.collection) {
            case (nil, .some): return true
            case (.some, nil): return false
            case (.some(let x), .some(let y)) where x != y: return x.localizedStandardCompare(y) == .orderedAscending
            default: break
            }
            let nameA = a.relativePath.split(separator: "/").last.map(String.init) ?? a.relativePath
            let nameB = b.relativePath.split(separator: "/").last.map(String.init) ?? b.relativePath
            let byName = nameA.localizedStandardCompare(nameB)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.relativePath.localizedStandardCompare(b.relativePath) == .orderedAscending
        }
        return ProjectMembership(members: members, excluded: excluded)
    }
}

private func hasSuffixIgnoringCase(_ name: String, _ suffix: String) -> Bool {
    name.lowercased().hasSuffix(suffix)
}

// MARK: Locator

/// One folder of the chain from a script's folder up to the walk bound.
public struct ProjectAncestor: Equatable, Sendable {
    /// Names of its `*.fountainproject` children (other names are ignored).
    public var projectFolders: [String]

    public init(projectFolders: [String]) { self.projectFolders = projectFolders }
}

public enum ProjectLocation: Equatable, Sendable {
    /// The script belongs to the project held by the ancestor at this index (0 = nearest).
    case project(rootIndex: Int)
    /// The ancestor at this index holds two or more `*.fountainproject`: it is reported, never guessed,
    /// and the walk does not go on above it.
    case ambiguous(rootIndex: Int)
    /// No ancestor holds a project.
    case loose
}

public enum ProjectLocator {
    /// I-P1: the nearest ancestor that holds any `*.fountainproject` decides. The walk bound (volume
    /// root, the user's home) is the caller's: the chain it passes already stops there.
    public static func locate(ancestors: [ProjectAncestor]) -> ProjectLocation {
        for (index, ancestor) in ancestors.enumerated() {
            let count = ancestor.projectFolders.filter { hasSuffixIgnoringCase($0, ".fountainproject") }.count
            if count == 1 { return .project(rootIndex: index) }
            if count > 1 { return .ambiguous(rootIndex: index) }
        }
        return .loose
    }
}
