import FountainCore
import Foundation

/// A project as the Welcome window lists it (plan step 4, mockup state `welcome`): name, collections with their script
/// counts, the last edit, and the script a click opens.
public struct WelcomeProject: Identifiable, Equatable, Sendable {
    public struct Collection: Equatable, Sendable {
        /// The folder, nil = the root of the project.
        public var folder: String?
        public var title: String
        public var count: Int
        public var colour: UInt32
    }

    /// The folder that contains `<Name>.fountainproject`.
    public var root: URL
    public var folderName: String
    public var name: String
    /// Empty until the project's folder has been read (the row shows its name first, the rest follows).
    public var collections: [Collection] = []
    public var scriptCount = 0
    public var lastEdited: Date?
    /// The script a click opens: the most recently opened one of the recents, else the first of the membership order.
    public var opens: URL?
    /// False until the project's folder has been listed.
    public var loaded = false
    public var id: String { root.path }
    /// The colour of the stack's top strip: the first collection's.
    public var colour: UInt32 { collections.first?.colour ?? CollectionPalette.main }

    /// The recents (most recent first) that belong to the project.
    public var recents: [URL]

    public init(root: URL, folderName: String, name: String, recents: [URL]) {
        self.root = root
        self.folderName = folderName
        self.name = name
        self.recents = recents
        opens = recents.first
    }

    /// The row once the folder was listed: `members` in the membership order, `modified` by relative path.
    public func withMembers(members: [ProjectMember], modified: [String: Date], rootTitle: String) -> WelcomeProject {
        var copy = self
        var groups: [Collection] = []
        let order = CollectionPalette.order(of: members.map(\.collection))
        for member in members {
            if let last = groups.indices.last, groups[last].folder == member.collection {
                groups[last].count += 1
            } else {
                groups.append(Collection(
                    folder: member.collection, title: member.collection ?? rootTitle, count: 1,
                    colour: CollectionPalette.rgb(of: member.collection, in: order)))
            }
        }
        copy.collections = groups
        copy.scriptCount = members.count
        copy.lastEdited = modified.values.max()
        // The most recently opened recent that is still a member; else the first script of the project.
        let root = self.root.resolvingSymlinksInPath().standardizedFileURL
        let memberPaths = Set(members.map(\.relativePath))
        let live = recents.first { url in
            memberPaths.contains(WelcomeListing.relativePath(of: url, below: root) ?? "")
        }
        copy.opens = live ?? members.first.map { root.appendingPathComponent($0.relativePath) }
        copy.loaded = true
        return copy
    }
}

/// Resolves the recent scripts to projects (plan step 4). Pure: the locator is a parameter, and nothing here touches the
/// main actor: the app runs `group` in a detached task (a test asserts it).
public enum WelcomeListing {
    public struct Located: Sendable, Equatable {
        public var root: URL
        public var folderName: String
        public init(root: URL, folderName: String) {
            self.root = root
            self.folderName = folderName
        }
    }

    public struct Grouped: Sendable, Equatable {
        /// In the order of the first (most recent) recent of each project.
        public var projects: [WelcomeProject]
        /// The recents that belong to no project, in their order.
        public var loose: [URL]
    }

    /// The path of `url` below `root` (both resolved), nil when it is not inside.
    public static func relativePath(of url: URL, below root: URL) -> String? {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    /// `recents` (most recent first) split into projects and loose scripts. Two recents of one project make ONE row. `locate`
    /// answers for one script (nil = loose); `name` gives a project's display name (the manifest's, else the folder's).
    public static func group(
        recents: [URL], locate: (URL) -> Located?, name: (Located) -> String
    ) -> Grouped {
        var projects: [WelcomeProject] = []
        var indexByRoot: [String: Int] = [:]
        var loose: [URL] = []
        for url in recents {
            guard let found = locate(url) else { loose.append(url); continue }
            let key = found.root.resolvingSymlinksInPath().standardizedFileURL.path + "/" + found.folderName
            if let i = indexByRoot[key] {
                projects[i].recents.append(url)
            } else {
                indexByRoot[key] = projects.count
                projects.append(WelcomeProject(root: found.root, folderName: found.folderName, name: name(found), recents: [url]))
            }
        }
        return Grouped(projects: projects, loose: loose)
    }

    /// The project's name when its manifest holds none: the folder without its extension.
    public static func folderTitle(_ folderName: String) -> String {
        folderName.lowercased().hasSuffix(".fountainproject") ? String(folderName.dropLast(".fountainproject".count)) : folderName
    }

    /// "4 scripts" text of a project row.
    public static func scriptsText(_ n: Int) -> String { Loc.count("welcome.scripts", n) }
}
