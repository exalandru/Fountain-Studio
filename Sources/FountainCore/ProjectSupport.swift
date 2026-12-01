import Foundation

// Shared plumbing of the project-folder codecs (`<Name>.fountainproject/`, docs/FORMAT.md "Project
// folder (format 1)"): the `format` gate of the project's own files, the reference to a passage of a
// script, and the sanitising helpers the five files share. Pure: no disk access.

/// The current major version of the files of a `.fountainproject` folder (`manifest.json`,
/// `world.json`, `canon.json`, `ideas.json`). Independent of `companionFormatVersion`, which the
/// script companion bumps on its own (a project's `bible.json` follows `bibleFormatVersion`).
public let projectFormatVersion = 1

/// Parses `text`, checks the `format` gate against `projectFormatVersion` and returns the root
/// object. Same rules and errors as the companion files (`companionRoot`).
func projectRoot(_ text: String) throws -> OrderedMap<JSONValue> {
    try companionRoot(text, current: projectFormatVersion)
}

// MARK: Limits

enum ProjectLimit {
    static let sourcesPerItem = 20
    static let sheetsPerItem = 50
    static let scriptPath = 1_024
    static let scene = 300
    static let quote = 500
    static let text = 4_000
    static let collectionName = 255
}

// MARK: SourceRef

/// Whether `path` is a valid relative script path inside a project: non-empty, at most 1 024 UTF-16
/// units, not absolute, no `..` component, no NUL, ending with `.fountain`. (A path never leaves the
/// project folder; it says nothing about whether the script exists or is a member.)
public func isProjectScriptPath(_ path: String) -> Bool {
    guard !path.isEmpty, path.utf16.count <= ProjectLimit.scriptPath else { return false }
    let bytes = Array(path.utf8)
    guard bytes.first != 0x2F, !bytes.contains(0) else { return false }
    guard path.utf8.count > ".fountain".utf8.count, path.utf8.reversed().starts(with: ".fountain".utf8.reversed())
    else { return false }
    for component in path.split(separator: "/", omittingEmptySubsequences: false)
    where component.utf8.elementsEqual("..".utf8) { return false }
    return true
}

/// A passage of a script: the script's relative path inside the project, the heading of its scene and
/// a quote. Never an offset (D-F): it is resolved against the current text when it is shown.
public struct SourceRef: Equatable, Sendable {
    /// Relative path inside the project, `isProjectScriptPath`.
    public var script: String
    /// Scene heading, at most 300 units.
    public var scene: String
    /// A quote of the passage, at most 500 units.
    public var quote: String

    public init(script: String, scene: String, quote: String) {
        self.script = script
        self.scene = scene
        self.quote = quote
    }

    func toJSON() -> JSONValue {
        .object(map([("script", .string(script)), ("scene", .string(scene)), ("quote", .string(quote))]))
    }

    /// One reference, or nil when it is malformed (not an object, a field that is not a string, an
    /// invalid script path). Unknown fields are not kept.
    static func parse(_ value: JSONValue) -> SourceRef? {
        guard isObjectLike(value) else { return nil }
        let rec = Rec(value)
        guard let script = rec.string("script"), isProjectScriptPath(script), let scene = rec.string("scene"),
            let quote = rec.string("quote")
        else { return nil }
        return SourceRef(
            script: script, scene: jsPrefix(scene, ProjectLimit.scene), quote: jsPrefix(quote, ProjectLimit.quote))
    }

    /// `sources`: at most the first 20 candidates, invalid ones dropped.
    static func parseList(_ value: JSONValue?) -> [SourceRef] {
        guard let raw = value?.arrayValue else { return [] }
        return raw.prefix(ProjectLimit.sourcesPerItem).compactMap { parse($0) }
    }

    static func toJSON(_ list: [SourceRef]) -> JSONValue { .array(list.map { $0.toJSON() }) }
}

// MARK: Shared readers

/// A list of sheet ids: at most the first 50 candidates; non-strings and invalid ids dropped, a
/// repeated id kept once.
func parseSheetIds(_ value: JSONValue?) -> [String] {
    guard let raw = value?.arrayValue else { return [] }
    var seen = Set<ExactString>()
    var out: [String] = []
    for candidate in raw.prefix(ProjectLimit.sheetsPerItem) {
        guard let id = candidate.stringValue, isCompanionId(id), seen.insert(ExactString(value: id)).inserted
        else { continue }
        out.append(id)
    }
    return out
}

func jsonStrings(_ list: [String]) -> JSONValue { .array(list.map { .string($0) }) }

/// The first `limit` candidates of a list that are objects, in file order; a malformed candidate is
/// dropped (`IdClaims` then reduces the ones that carry an id).
func objectCandidates(_ value: JSONValue?, limit: Int) -> [Rec] {
    guard let raw = value?.arrayValue else { return [] }
    return raw.prefix(limit).filter { isObjectLike($0) }.map { Rec($0) }
}

/// Reads the `id` of every candidate and applies the bible's rule: an invalid id drops the entry, a
/// repeated id keeps the first, and a candidate dropped later for another reason has already claimed
/// its id (`claim` is called before the other checks, in file order).
struct IdClaims {
    private var seen = Set<ExactString>()

    /// The id when it is valid and not yet claimed; claims it.
    mutating func claim(_ rec: Rec) -> String? {
        guard let id = rec.string("id"), isCompanionId(id), seen.insert(ExactString(value: id)).inserted else {
            return nil
        }
        return id
    }
}

/// A single-line free text (a title, a label): whitespace runs collapsed, trimmed, at most `limit`
/// units. Trimmed again after the cut so that reading the written value gives it back.
func sanitizeLine(_ value: String, limit: Int) -> String {
    collapseSpaces(jsPrefix(collapseSpaces(value), limit))
}

/// The name of a collection: the name of a subfolder of the project folder. Non-empty, at most 255
/// UTF-16 units, no `/`, no NUL, no leading dot.
public func isCollectionFolderName(_ name: String) -> Bool {
    guard !name.isEmpty, name.utf16.count <= ProjectLimit.collectionName else { return false }
    let bytes = name.utf8
    return bytes.first != 0x2E && !bytes.contains(0x2F) && !bytes.contains(0)
}
