import FountainCore
import Foundation

/// What the navigator's project popover lists (plan step 4, mockup state `project`): the project's scripts grouped by
/// collection, the root first, each with a status line, page count and runtime, from the project index. Pure: the
/// file dates, the set of open scripts and the clock are inputs.
public struct ProjectPopoverModel: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        /// Path below the project root.
        public var path: String
        public var name: String
        public var collection: String?
        public var isCurrent: Bool
        public var isOpen: Bool
        /// The file's modification date, nil when the file could not be read.
        public var edited: Date?
        /// "2 h ago" wording of `edited` (already localized), nil when it is not known.
        public var editedText: String?
        /// The title page's revision line ("Draft 2"), empty when there is none.
        public var draft: String
        public var pages: Int
        public var minutes: Int
        public var colour: UInt32
        public var id: String { path }

        /// "Open now · Draft 2 · edited yesterday": every part is left out when it is not known.
        public var statusLine: String {
            var parts: [String] = []
            if isOpen { parts.append(Loc.string("project.popover.open")) }
            if !draft.isEmpty { parts.append(draft) }
            if let editedText { parts.append(Loc.format("project.popover.edited", editedText)) }
            return parts.joined(separator: " · ")
        }
    }

    public struct Group: Identifiable, Equatable, Sendable {
        /// The collection folder, nil = the root of the project.
        public var collection: String?
        /// The heading: the folder's name, or "Main story" for the root.
        public var title: String
        public var colour: UInt32
        public var rows: [Row]
        public var id: String { collection ?? "" }
        /// "1 script" / "3 scripts".
        public var countText: String { Loc.count("project.popover.scripts", rows.count) }
    }

    public var projectName: String
    public var groups: [Group]
    /// The collection folders in the membership order (what every colour is taken from).
    public var collectionOrder: [String]
    /// Where "New script in …" creates: the current script's collection (nil = the root).
    public var targetCollection: String?
    /// The footer's name for that target.
    public var targetTitle: String { targetCollection ?? Loc.string("project.root.name") }

    /// - Parameters:
    ///   - index: the project's index (root scripts first, then collection by collection, by name).
    ///   - currentPath: the script of this window (path below the root).
    ///   - openPaths: the scripts open in ANY window of the project.
    ///   - modified: file modification dates by path.
    ///   - now / locale: for the relative "edited" text.
    public init(
        index: ProjectIndex, projectName: String, currentPath: String?, openPaths: Set<String>,
        modified: [String: Date], now: Date = Date(), locale: Locale = .current
    ) {
        self.projectName = projectName
        var groups: [Group] = []
        let order = CollectionPalette.order(of: index.scripts.map(\.collection))
        self.collectionOrder = order
        for script in index.scripts {
            let edited = modified[script.path]
            let row = Row(
                path: script.path, name: script.name, collection: script.collection,
                isCurrent: script.path == currentPath, isOpen: openPaths.contains(script.path),
                edited: edited, editedText: edited.map { Self.relativeText($0, now: now, locale: locale) },
                draft: script.analysis.subtitle,
                pages: script.analysis.stats.pages, minutes: script.analysis.stats.minutes,
                colour: CollectionPalette.rgb(of: script.collection, in: order))
            if let last = groups.indices.last, groups[last].collection == script.collection {
                groups[last].rows.append(row)
            } else {
                groups.append(Group(
                    collection: script.collection, title: script.collection ?? Loc.string("project.root.name"),
                    colour: CollectionPalette.rgb(of: script.collection, in: order), rows: [row]))
            }
        }
        self.groups = groups
        targetCollection = currentPath.flatMap(Self.collection(ofPath:))
    }

    /// The collection of a path below the project root: its first folder, nil for a file at the root.
    public static func collection(ofPath path: String) -> String? {
        let parts = path.split(separator: "/")
        return parts.count > 1 ? String(parts[0]) : nil
    }

    /// The relative wording of an edit date (`RelativeDates.text`): "just now", "2 h ago", "yesterday", "October".
    public static func relativeText(_ date: Date, now: Date, locale: Locale) -> String {
        RelativeDates.text(for: date, now: now, locale: locale)
    }
}

/// The names the window shows for a script of a project (toolbar and window title).
public enum ProjectTitles {
    /// The window's title (Window menu, Mission Control, tab): "Script — Project"; a loose script is just its name.
    public static func windowTitle(script: String, project: String?) -> String {
        guard let project, !project.isEmpty else { return script }
        return script + " — " + project
    }
}
