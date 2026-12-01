import FountainCore
import Foundation

/// One script of a project as the index holds it: where it is, what it is called, what the parse found.
public struct ProjectIndexScript: Sendable, Equatable, Identifiable {
    /// Path below the project root (`ProjectMember.relativePath`); empty for the index of a loose script.
    public var path: String
    /// File name without the extension.
    public var name: String
    /// The collection folder, nil at the root of the project.
    public var collection: String?
    public var analysis: ScriptAnalysis
    /// When the file was last modified on disk; nil for a loose script or when the date is unknown. Orders the scripts
    /// "most recently modified first" (the peek's lines, the last appearance).
    public var modified: Date?
    public var id: String { path }

    public init(path: String, name: String, collection: String?, analysis: ScriptAnalysis, modified: Date? = nil) {
        self.path = path
        self.name = name
        self.collection = collection
        self.analysis = analysis
        self.modified = modified
    }
}

/// What the project knows about its scripts, derived and never stored (D-B, I4): one `ScriptAnalysis` per
/// member script, in the order of the membership (root scripts first, then collection by collection). The
/// cross-script facts of the Bible are computed from it (`BibleModel`). A loose script is an index of one.
public struct ProjectIndex: Sendable, Equatable {
    public var scripts: [ProjectIndexScript]

    public init(scripts: [ProjectIndexScript] = []) { self.scripts = scripts }

    /// The index of one script (a script outside any project).
    public init(single analysis: ScriptAnalysis) {
        scripts = [ProjectIndexScript(path: "", name: "", collection: nil, analysis: analysis)]
    }

    public func script(at path: String) -> ProjectIndexScript? { scripts.first { $0.path == path } }

    /// The scripts most recently modified first; those without a date last; equal or unknown dates keep the order of the
    /// membership.
    public var scriptsByRecency: [ProjectIndexScript] {
        scripts.enumerated().sorted { a, b in
            switch (a.element.modified, b.element.modified) {
            case (let x?, let y?): return x != y ? x > y : a.offset < b.offset
            case (nil, nil): return a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            }
        }.map(\.element)
    }

    /// The same index with the analysis of `path` replaced (the live text of an open document wins, I-P6).
    /// Unchanged when `path` is not a member.
    public func replacing(path: String, with analysis: ScriptAnalysis) -> ProjectIndex {
        guard let i = scripts.firstIndex(where: { $0.path == path }) else { return self }
        var copy = self
        copy.scripts[i].analysis = analysis
        return copy
    }

    /// The display name of a member: its file name without the extension.
    public static func displayName(of path: String) -> String {
        let file = path.split(separator: "/").last.map(String.init) ?? path
        return file.hasSuffix(".fountain") ? String(file.dropLast(".fountain".count)) : file
    }
}

/// The disk part of the index: which analyses of unchanged files can be reused. Keyed by relative path and
/// validated by (size, modification date). A value; the indexer returns the next one.
public struct ProjectIndexCache: Sendable {
    public struct Stamp: Sendable, Equatable {
        public var size: Int
        public var modified: Date
        public init(size: Int, modified: Date) {
            self.size = size
            self.modified = modified
        }
    }
    public var entries: [String: (stamp: Stamp, analysis: ScriptAnalysis)] = [:]
    public init() {}

    public func analysis(for path: String, stamp: Stamp) -> ScriptAnalysis? {
        guard let hit = entries[path], hit.stamp == stamp else { return nil }
        return hit.analysis
    }
}
