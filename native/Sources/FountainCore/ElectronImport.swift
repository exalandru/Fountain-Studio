import Foundation

// One-way import of the Electron companions into the companion folder (plan D12, invariant I6).
// Pure: it maps decoded old files to the new models and lists, in `ImportReport`, everything it
// does not carry over. File access (reading the old files, copying pictures and version files,
// writing the new folder) belongs to FountainStore. This whole file is deleted once the owner's
// scripts are migrated.
//
// Old formats (frozen TypeScript): `<script>.fountain.appdata.json`, `<script>.fountain.bible.json`
// with pictures in `<script>.fountain.bible.images/`, and `<script>.fountain.snapshots/` with
// `index.json`.

// MARK: Old models

/// The Electron `revision` object (`snapshotId` is a version id in the new format).
public struct ElectronRevision: Equatable, Sendable {
    public var snapshotId: String?
    public var lockedAt: Double?
    public var colour: RevisionColour
}

/// `AppData` of `src/shared/appdata`, as `parseAppData` returns it.
public struct ElectronAppData: Equatable, Sendable {
    public var sidebar: SidebarState
    public var preview: PreviewState
    public var timeline: TimelineState
    public var corkboard: CorkboardState
    public var revision: ElectronRevision
    public var rewrite: RewriteState
    public var inconsistencies: FindingsState
    public var voiceConsistency: OrderedMap<FindingsState>
    public var repetitions: FindingsState
    /// Paths of fields the old sanitizer drops (the importer reports them).
    public var unknownFields: [String]
    /// Findings and voice analyses the sanitizer dropped.
    var droppedFindings: [(path: String, count: Int)]
    var droppedVoices: Int

    public static func == (a: ElectronAppData, b: ElectronAppData) -> Bool {
        a.sidebar == b.sidebar && a.preview == b.preview && a.timeline == b.timeline
            && a.corkboard == b.corkboard && a.revision == b.revision && a.rewrite == b.rewrite
            && a.inconsistencies == b.inconsistencies && a.voiceConsistency == b.voiceConsistency
            && a.repetitions == b.repetitions && a.unknownFields == b.unknownFields
    }

    /// `parseAppData`: nil on anything that is not a version 1 object.
    public static func parse(_ raw: String) -> ElectronAppData? {
        guard let value = try? JSONValue.parse(raw), isObjectLike(value) else { return nil }
        let root = Rec(value)
        guard root.number("version") == 1 else { return nil }

        var unknown: [String] = []
        func collect(_ prefix: String, _ extra: OrderedMap<JSONValue>) {
            for key in extra.keys { unknown.append(prefix.isEmpty ? key : "\(prefix).\(key)") }
        }
        collect("", root.extra(known: ["version", "sidebar", "preview", "timeline", "corkboard",
                                         "revision", "rewrite", "inconsistencies", "voiceConsistency",
                                         "repetitions"]))

        var sidebar = SidebarState.parse(root["sidebar"])
        collect("sidebar", sidebar.extra); sidebar.extra = OrderedMap()
        var preview = PreviewState.parse(root["preview"])
        collect("preview", preview.extra); preview.extra = OrderedMap()
        var timeline = TimelineState.parse(root["timeline"])
        collect("timeline", timeline.extra); timeline.extra = OrderedMap()
        var corkboard = CorkboardState.parse(root["corkboard"])
        collect("corkboard", corkboard.extra); corkboard.extra = OrderedMap()
        var rewrite = RewriteState.parse(root["rewrite"])
        collect("rewrite", rewrite.extra); rewrite.extra = OrderedMap()

        let revisionRec = Rec(root["revision"])
        collect("revision", revisionRec.extra(known: ["snapshotId", "lockedAt", "colour"]))
        let shared = RevisionState.parse(root["revision"], idKey: "snapshotId")

        var dropped: [(path: String, count: Int)] = []
        func findings(_ key: String) -> FindingsState {
            var state = FindingsState.parse(root[key])
            collect(key, state.extra); state.extra = OrderedMap()
            let rawCount = Rec(root[key])["items"]?.arrayValue?.count ?? 0
            if rawCount > state.items.count { dropped.append((path: key, count: rawCount - state.items.count)) }
            return state
        }
        let inconsistencies = findings("inconsistencies")
        let repetitions = findings("repetitions")

        let assistant = AssistantState.parse(
            rewrite: nil, inconsistencies: nil, voiceConsistency: root["voiceConsistency"], repetitions: nil)
        var voices = assistant.voiceConsistency
        var droppedVoices = 0
        if let raw = root["voiceConsistency"] { droppedVoices = max(0, jsEntries(raw).count - voices.count) }
        for (name, state) in voices.entries {
            var copy = state
            collect("voiceConsistency.\(name)", copy.extra)
            copy.extra = OrderedMap()
            voices[name] = copy
        }
        let rawVoices = root["voiceConsistency"].map(jsEntries) ?? []
        for (name, value) in rawVoices.prefix(AssistantState.maxVoices) where isObjectLike(value) {
            let list = Rec(value)["items"]?.arrayValue?.count ?? 0
            let kept = voices[jsPrefix(name, 200)]?.items.count ?? 0
            if list > kept { dropped.append((path: "voiceConsistency.\(jsPrefix(name, 200))", count: list - kept)) }
        }

        return ElectronAppData(
            sidebar: sidebar, preview: preview, timeline: timeline, corkboard: corkboard,
            revision: ElectronRevision(snapshotId: shared.id, lockedAt: shared.lockedAt, colour: shared.colour),
            rewrite: rewrite, inconsistencies: inconsistencies, voiceConsistency: voices,
            repetitions: repetitions, unknownFields: unknown, droppedFindings: dropped,
            droppedVoices: droppedVoices)
    }
}

/// `Bible` of `src/shared/bible`, as `parseBible` returns it.
public struct ElectronBible: Equatable, Sendable {
    public var entries: [BibleEntry]
    /// False when the file was not a version 1 bible (`parseBible` then returns an empty bible).
    public var isValid: Bool
    var notes: BibleReadNotes

    public static func == (a: ElectronBible, b: ElectronBible) -> Bool {
        a.entries == b.entries && a.isValid == b.isValid
    }

    public static func parse(_ raw: String) -> ElectronBible {
        var notes = BibleReadNotes()
        guard let value = try? JSONValue.parse(raw), isObjectLike(value) else {
            return ElectronBible(entries: [], isValid: false, notes: notes)
        }
        let root = Rec(value)
        guard root.number("version") == 1, root["entries"]?.arrayValue != nil else {
            return ElectronBible(entries: [], isValid: false, notes: notes)
        }
        // The Electron picture is named after the id and is always WebP.
        let entries = parseBibleEntries(
            root["entries"], keepsUnknownFields: false,
            isImageValid: { exactlyEqual($0, "\($1).webp") }, notes: &notes)
        for key in root.extra(known: ["version", "entries"]).keys { notes.unknownFields.append(key) }
        return ElectronBible(entries: entries, isValid: true, notes: notes)
    }
}

/// `SnapshotMeta` of `src/shared/snapshots`.
public struct ElectronSnapshotMeta: Equatable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Double
    public var byteLength: Double
    public var lineCount: Double
    public var sceneCount: Double

    public init(id: String, name: String, createdAt: Double, byteLength: Double, lineCount: Double, sceneCount: Double) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.byteLength = byteLength
        self.lineCount = lineCount
        self.sceneCount = sceneCount
    }
}

/// `SnapshotIndexInterpretation`.
public enum ElectronSnapshotIndex: Equatable, Sendable {
    case ok([ElectronSnapshotMeta])
    case unreadable
    case invalidSchema

    /// `interpretSnapshotIndex`: newest first, at most 50, first of a duplicated id kept.
    public static func interpret(_ raw: String) -> ElectronSnapshotIndex {
        interpretWithNotes(raw).index
    }

    static func interpretWithNotes(_ raw: String) -> (index: ElectronSnapshotIndex, notes: VersionReadNotes) {
        var notes = VersionReadNotes()
        guard let value = try? JSONValue.parse(raw) else { return (.unreadable, notes) }
        guard isObjectLike(value) else { return (.invalidSchema, notes) }
        let root = Rec(value)
        guard root.number("version") == 1, let list = root["snapshots"], list.arrayValue != nil else {
            return (.invalidSchema, notes)
        }
        let known = ["id", "name", "createdAt", "byteLength", "lineCount", "sceneCount"]
        var unknownPaths: [String] = []
        let entries = parseVersionEntries(list, notes: &notes) { rec, position in
            guard let id = rec.string("id"), isCompanionId(id) else { return nil }
            let createdAt = nonNegativeInteger(rec.number("createdAt"))
            if createdAt == 0 { return nil }
            for key in rec.extra(known: known).keys { unknownPaths.append("snapshots[\(position)].\(key)") }
            return VersionEntry(
                id: id, name: sanitizeVersionName(rec["name"], fallback: "Instantané"), date: createdAt,
                file: "",
                stats: VersionStats(
                    bytes: nonNegativeInteger(rec.number("byteLength")),
                    lines: nonNegativeInteger(rec.number("lineCount")),
                    scenes: nonNegativeInteger(rec.number("sceneCount"))))
        }
        notes.unknownFields += unknownPaths
        for key in root.extra(known: ["version", "snapshots"]).keys { notes.unknownFields.append(key) }
        return (
            .ok(
                entries.map {
                    ElectronSnapshotMeta(
                        id: $0.id, name: $0.name, createdAt: $0.date, byteLength: $0.stats.bytes,
                        lineCount: $0.stats.lines, sceneCount: $0.stats.scenes)
                }), notes
        )
    }
}

// MARK: Report

/// What the import did not carry over. Empty when everything the old files held has a place in
/// the new folder.
public struct ImportReport: Equatable, Sendable {
    public enum Source: String, Sendable { case appdata, bible, snapshots }

    public enum Kind: String, Sendable {
        /// The file is not readable as its format: nothing of it is imported.
        case unreadableFile
        /// A field this reader does not know (a newer or foreign writer): not carried.
        case unknownField
        /// Entries (bible sheets, versions, findings, voice analyses) the sanitiser dropped.
        case droppedEntries
        case droppedAliases
        /// A sheet's picture reference that is not `<id>.webp`.
        case ignoredImage
        /// A referenced picture that is not in the pictures folder.
        case missingImage
        /// A picture in the folder no sheet references.
        case orphanImage
        /// An index entry without its `.fountain` file.
        case missingVersionFile
        /// A `.fountain` file in the versions folder the index does not list.
        case orphanVersionFile
        /// The locked revision points at a version that was not imported.
        case danglingRevisionLock
    }

    public struct Item: Equatable, Sendable {
        public var source: Source
        public var kind: Kind
        public var path: String
        public var count: Int
    }

    public var items: [Item] = []
    public var isEmpty: Bool { items.isEmpty }

    mutating func add(_ source: Source, _ kind: Kind, _ path: String, count: Int = 1) {
        items.append(Item(source: source, kind: kind, path: path, count: count))
    }
}

/// A file the store must copy for the import (never rewritten, never deleted from the old place).
public struct ImportFileCopy: Equatable, Sendable {
    public enum Kind: String, Sendable { case biblePicture, versionFile }
    public var kind: Kind
    /// Name in the old folder (`<script>.fountain.bible.images/`, `<script>.fountain.snapshots/`).
    public var from: String
    /// Name in the new folder (`bible/`, `versions/`).
    public var to: String

    public init(kind: Kind, from: String, to: String) {
        self.kind = kind
        self.from = from
        self.to = to
    }
}

/// What the importer is given: the text of the old files (nil when absent) and, when known, the
/// names found in the old pictures and versions folders.
public struct ElectronCompanions: Sendable {
    public var appdata: String?
    public var bible: String?
    public var snapshotsIndex: String?
    public var bibleImageFiles: [String]?
    public var versionFiles: [String]?
    /// The zone the Electron build ran in: version file names carry a local time stamp.
    public var timeZone: TimeZone

    public init(
        appdata: String? = nil, bible: String? = nil, snapshotsIndex: String? = nil,
        bibleImageFiles: [String]? = nil, versionFiles: [String]? = nil, timeZone: TimeZone = .current
    ) {
        self.appdata = appdata
        self.bible = bible
        self.snapshotsIndex = snapshotsIndex
        self.bibleImageFiles = bibleImageFiles
        self.versionFiles = versionFiles
        self.timeZone = timeZone
    }
}

public struct ElectronImportResult: Equatable, Sendable {
    /// nil when there was no (readable) appdata file: nothing to write.
    public var project: ProjectFile?
    public var bible: BibleFile?
    public var versions: VersionsIndex?
    public var copies: [ImportFileCopy]
    public var report: ImportReport
}

// MARK: Mapping

public enum ElectronImport {
    /// `appdata` -> `project.json`. Every field has a destination (FORMAT.md inventory).
    public static func project(from old: ElectronAppData) -> ProjectFile {
        var project = ProjectFile()
        project.view.sidebar = old.sidebar
        project.view.preview = old.preview
        project.view.timeline = old.timeline
        project.view.corkboard = old.corkboard
        project.revision.versionId = old.revision.snapshotId
        project.revision.lockedAt = old.revision.lockedAt
        project.revision.colour = old.revision.colour
        project.assistant.rewrite = old.rewrite
        project.assistant.inconsistencies = old.inconsistencies
        project.assistant.voiceConsistency = old.voiceConsistency
        project.assistant.repetitions = old.repetitions
        return project
    }

    /// `bible.json` -> `bible.json`: same sheets, pictures keep their `<id>.webp` name.
    public static func bible(from old: ElectronBible) -> BibleFile { BibleFile(entries: old.entries) }

    /// `snapshots/index.json` -> `versions/index.json`: one entry per version, the file keeps the
    /// name the Electron build gave it.
    public static func versions(from old: [ElectronSnapshotMeta], timeZone: TimeZone) -> VersionsIndex {
        let naming = VersionNaming.electron(timeZone: timeZone)
        return VersionsIndex(
            versions: old.map {
                VersionEntry(
                    id: $0.id, name: $0.name, date: $0.createdAt,
                    file: naming.fileName(id: $0.id, name: $0.name, createdAt: $0.createdAt),
                    stats: VersionStats(bytes: $0.byteLength, lines: $0.lineCount, scenes: $0.sceneCount))
            })
    }

    /// The whole import, with its report.
    public static func run(_ input: ElectronCompanions) -> ElectronImportResult {
        var report = ImportReport()
        var copies: [ImportFileCopy] = []
        var project: ProjectFile?
        var bible: BibleFile?
        var versions: VersionsIndex?

        if let text = input.appdata {
            if let old = ElectronAppData.parse(text) {
                project = Self.project(from: old)
                for path in old.unknownFields { report.add(.appdata, .unknownField, path) }
                for (path, count) in old.droppedFindings { report.add(.appdata, .droppedEntries, path, count: count) }
                if old.droppedVoices > 0 {
                    report.add(.appdata, .droppedEntries, "voiceConsistency", count: old.droppedVoices)
                }
            } else {
                report.add(.appdata, .unreadableFile, "appdata")
            }
        }

        if let text = input.bible {
            let old = ElectronBible.parse(text)
            if old.isValid {
                var file = Self.bible(from: old)
                let notes = old.notes
                if notes.droppedEntries > 0 { report.add(.bible, .droppedEntries, "entries", count: notes.droppedEntries) }
                for path in notes.unknownFields { report.add(.bible, .unknownField, path) }
                for (id, count) in notes.droppedAliases { report.add(.bible, .droppedAliases, id, count: count) }
                for (id, value) in notes.ignoredImages { report.add(.bible, .ignoredImage, "\(id): \(value)") }
                if let present = input.bibleImageFiles {
                    var referenced = Set<ExactString>()
                    for index in file.entries.indices {
                        guard let image = file.entries[index].image else { continue }
                        referenced.insert(ExactString(value: image))
                        if present.contains(where: { exactlyEqual($0, image) }) {
                            copies.append(ImportFileCopy(kind: .biblePicture, from: image, to: image))
                        } else {
                            file.entries[index].image = nil
                            report.add(.bible, .missingImage, image)
                        }
                    }
                    for name in present.sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) })
                    where !referenced.contains(ExactString(value: name)) {
                        report.add(.bible, .orphanImage, name)
                    }
                } else {
                    for entry in file.entries {
                        if let image = entry.image { copies.append(ImportFileCopy(kind: .biblePicture, from: image, to: image)) }
                    }
                }
                bible = file
            } else {
                report.add(.bible, .unreadableFile, "bible")
            }
        }

        var keptVersionIds = Set<ExactString>()
        if let text = input.snapshotsIndex {
            let (interpreted, notes) = ElectronSnapshotIndex.interpretWithNotes(text)
            if case .ok(let metas) = interpreted {
                var index = Self.versions(from: metas, timeZone: input.timeZone)
                if notes.droppedEntries > 0 { report.add(.snapshots, .droppedEntries, "snapshots", count: notes.droppedEntries) }
                for path in notes.unknownFields { report.add(.snapshots, .unknownField, path) }
                var referenced = Set<ExactString>()
                var kept: [VersionEntry] = []
                for entry in index.versions {
                    referenced.insert(ExactString(value: entry.file))
                    if let present = input.versionFiles, !present.contains(where: { exactlyEqual($0, entry.file) }) {
                        report.add(.snapshots, .missingVersionFile, entry.file)
                        continue
                    }
                    copies.append(ImportFileCopy(kind: .versionFile, from: entry.file, to: entry.file))
                    keptVersionIds.insert(ExactString(value: entry.id))
                    kept.append(entry)
                }
                index.versions = kept
                versions = index
                if let present = input.versionFiles {
                    for name in orphanVersionFiles(present, referenced: referenced) {
                        report.add(.snapshots, .orphanVersionFile, name)
                    }
                }
            } else {
                report.add(.snapshots, .unreadableFile, "snapshots/index.json")
                if let present = input.versionFiles {
                    for name in orphanVersionFiles(present, referenced: []) {
                        report.add(.snapshots, .orphanVersionFile, name)
                    }
                }
            }
        }

        if let id = project?.revision.versionId, !keptVersionIds.contains(ExactString(value: id)) {
            report.add(.appdata, .danglingRevisionLock, id)
        }
        return ElectronImportResult(project: project, bible: bible, versions: versions, copies: copies, report: report)
    }

    private static func orphanVersionFiles(_ present: [String], referenced: Set<ExactString>) -> [String] {
        present.filter { $0.hasSuffix(".fountain") && !$0.hasPrefix(".") && !referenced.contains(ExactString(value: $0)) }
            .sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
    }
}
