import FountainCore
import Foundation

// Discovery and membership on the real file system (plan I-P1, I-P2). The decisions are Core's
// (`ProjectLocator.locate`, `ProjectMembership.resolve`); this file only lists what is on disk. Nothing
// here follows a symlink and nothing writes.

/// What `ProjectLocator.find(forScript:)` found.
public enum ProjectDiscovery: Equatable, Sendable {
    /// The script belongs to the project held by `root` (the folder that contains `folderName`).
    case project(root: URL, folderName: String)
    /// `folder` holds two or more `*.fountainproject` (`names`, sorted): reported, never guessed.
    case ambiguous(folder: URL, names: [String])
    /// No folder up to the walk bound holds a project.
    case loose
}

extension ProjectLocator {
    /// The project of a script: the ancestors of its folder, nearest first, each listed for its child
    /// DIRECTORIES (a symlink never counts) whose name ends in `.fountainproject` (case-insensitive); Core
    /// decides. The chain stops after the user's home directory (home included, nothing above it) or at the
    /// root of the script's volume, whichever comes first. `script` is resolved with
    /// `resolvingSymlinksInPath` once, here; the walk itself only goes to parents and never follows a link.
    /// `home` is injectable for tests.
    public static func find(
        forScript script: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ProjectDiscovery {
        let start = script.resolvingSymlinksInPath().deletingLastPathComponent()
        let home = home.resolvingSymlinksInPath()
        let volume = (try? start.resourceValues(forKeys: [.volumeURLKey]))?.volume?.resolvingSymlinksInPath()
        var folders: [URL] = []
        var current = start
        while true {
            folders.append(current)
            if current.path == home.path { break }
            if let volume, current.path == volume.path { break }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        let listed = folders.map { projectFolders(in: $0) }
        switch locate(ancestors: listed.map { ProjectAncestor(projectFolders: $0) }) {
        case .project(let index):
            return .project(root: folders[index], folderName: listed[index].first { isProjectName($0) }!)
        case .ambiguous(let index):
            return .ambiguous(folder: folders[index], names: listed[index].filter(isProjectName).sorted())
        case .loose:
            return .loose
        }
    }

    private static func isProjectName(_ name: String) -> Bool { name.lowercased().hasSuffix(".fountainproject") }

    /// The names of the real subdirectories of `folder` that look like a project folder.
    private static func projectFolders(in folder: URL) -> [String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        else { return [] }
        return children.compactMap { child in
            guard isProjectName(child.lastPathComponent),
                let values = try? child.resourceValues(forKeys: Set(keys)),
                values.isSymbolicLink != true, values.isDirectory == true
            else { return nil }
            return child.lastPathComponent
        }
    }
}

/// I-P2 on disk: lists a project root and lets Core decide which `.fountain` files are its scripts.
public enum ProjectScanner {
    /// Lists `root` WITHOUT following symlinks and returns Core's decision. With `prune` (the default) the
    /// walk does not descend into what Core excludes anyway (symlinks, hidden entries, packages,
    /// `*.fountainstudio`, `*.fountainproject`, a subfolder holding a project of its own): it only saves
    /// work, the members are the same with or without it (a test holds that). A folder that cannot be
    /// listed yields no entries.
    public static func scan(root: URL, prune: Bool = true) -> ProjectMembership {
        ProjectMembership.resolve(entries: entries(root: root, prune: prune))
    }

    static func entries(root: URL, prune: Bool) -> [ProjectEntry] {
        let fm = FileManager.default
        // `enumerator(atPath:)` yields paths relative to `root`; it lists a symlink and does not descend it.
        guard let walker = fm.enumerator(atPath: root.path) else { return [] }
        var out: [ProjectEntry] = []
        let keys: Set<URLResourceKey> = [.isPackageKey, .isHiddenKey]
        while let relative = walker.nextObject() as? String {
            let components = relative.split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }
            let url = root.appendingPathComponent(relative)
            let type = (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
            let isSymlink = type == .typeSymbolicLink
            let isDirectory = type == .typeDirectory
            let values = try? url.resourceValues(forKeys: keys)
            let entry = ProjectEntry(
                components: components, isDirectory: isDirectory, isSymlink: isSymlink,
                isPackage: values?.isPackage ?? false, isHidden: values?.isHidden ?? false)
            out.append(entry)
            guard prune, isDirectory else { continue }
            let name = components.last!.lowercased()
            if isSymlink || entry.isHidden || name.hasPrefix(".") || entry.isPackage
                || name.hasSuffix(".fountainstudio") || name.hasSuffix(".fountainproject")
            {
                walker.skipDescendants()
            } else if holdsProject(url) {
                // A nested project owns this subtree. Its project folder is still listed (Core needs it to
                // recognise the nesting), nothing else is.
                for child in (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
                where child.lowercased().hasSuffix(".fountainproject") {
                    let childURL = url.appendingPathComponent(child)
                    let childType = (try? fm.attributesOfItem(atPath: childURL.path))?[.type] as? FileAttributeType
                    out.append(
                        ProjectEntry(
                            components: components + [child], isDirectory: childType == .typeDirectory,
                            isSymlink: childType == .typeSymbolicLink))
                }
                walker.skipDescendants()
            }
        }
        return out
    }

    private static func holdsProject(_ folder: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .contains { $0.lowercased().hasSuffix(".fountainproject") }
    }
}
