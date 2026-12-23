import Foundation

// `script.json` of the companion folder (docs/FORMAT.md; `project.json` before companion format 2, same schema):
// per-script state that used to live in
// `<script>.fountain.appdata.json`. The validation rules are the ones of
// `src/shared/appdata/index.ts` (`parseAppData`); what changes is the container: `format`
// instead of `version`, grouped sections, and unknown fields are kept instead of dropped.

/// A filter text as `script.json` keeps it: at most 200 UTF-16 units.
public func sanitizeViewFilter(_ text: String) -> String { jsPrefix(text, 200) }

public enum SidebarTab: String, Sendable, CaseIterable { case structure, locations, characters }
public enum PreviewTab: String, Sendable, CaseIterable { case statistics, preview, syntax }
public enum TimelineColourMode: String, Sendable, CaseIterable { case intExt, timeOfDay }
public enum CorkboardColourMode: String, Sendable, CaseIterable { case intExt, timeOfDay, none }
/// How the Board groups its cards (a minor addition to format 1: the Electron build did not store it).
public enum CorkboardGrouping: String, Sendable, CaseIterable { case act, location, character }
/// What the Timeline's rows show (a minor addition to format 1).
public enum TimelineLanesChoice: String, Sendable, CaseIterable { case colour, characters, locations }

public enum RewriteTone: String, Sendable, CaseIterable {
    case neutral, concise, cinematic, dramatic, comic, formal, colloquial, custom
}

public enum FindingType: String, Sendable, CaseIterable {
    case continuity, chronology, character, location, plot, dialogue, voice, repetition
}

public enum FindingSeverity: String, Sendable, CaseIterable { case info, minor, major }
public enum FindingStatus: String, Sendable, CaseIterable { case open, ignored, resolved }

/// A passage an AI finding points at.
public struct FindingReference: Equatable, Sendable {
    public var sceneNumber: String
    public var heading: String
    public var quote: String

    public init(sceneNumber: String, heading: String, quote: String) {
        self.sceneNumber = sceneNumber
        self.heading = heading
        self.quote = quote
    }
}

/// One finding of an AI analysis (`AiInconsistency`).
public struct Finding: Equatable, Sendable {
    public var id: String
    public var type: FindingType
    public var severity: FindingSeverity
    public var description: String
    public var references: [FindingReference]
    public var suggestion: String
    public var status: FindingStatus

    public init(
        id: String, type: FindingType, severity: FindingSeverity, description: String,
        references: [FindingReference] = [], suggestion: String = "", status: FindingStatus = .open
    ) {
        self.id = id
        self.type = type
        self.severity = severity
        self.description = description
        self.references = references
        self.suggestion = suggestion
        self.status = status
    }

    func toJSON() -> JSONValue {
        .object(
            map([
                ("id", .string(id)), ("type", .string(type.rawValue)),
                ("severity", .string(severity.rawValue)), ("description", .string(description)),
                (
                    "references",
                    .array(
                        references.map {
                            .object(
                                map([
                                    ("sceneNumber", .string($0.sceneNumber)),
                                    ("heading", .string($0.heading)), ("quote", .string($0.quote)),
                                ]))
                        })
                ),
                ("suggestion", .string(suggestion)), ("status", .string(status.rawValue)),
            ]))
    }

    /// `parseInconsistencyItems` of appdata: at most 500 findings, malformed ones dropped.
    static func parseList(_ value: JSONValue?) -> [Finding] {
        guard let candidates = value?.arrayValue else { return [] }
        return candidates.prefix(500).compactMap { candidate -> Finding? in
            guard isObjectLike(candidate) else { return nil }
            let item = Rec(candidate)
            guard let id = item.string("id"), let description = item.string("description"),
                let type = item.string("type").flatMap(FindingType.init(rawValue:)),
                let severity = item.string("severity").flatMap(FindingSeverity.init(rawValue:))
            else { return nil }
            let status = item.string("status").flatMap(FindingStatus.init(rawValue:)) ?? .open
            var references: [FindingReference] = []
            if let list = item["references"]?.arrayValue {
                for referenceValue in list.prefix(20) {
                    guard isObjectLike(referenceValue) else { continue }
                    let reference = Rec(referenceValue)
                    guard let number = reference.string("sceneNumber"),
                        let heading = reference.string("heading"), let quote = reference.string("quote")
                    else { continue }
                    references.append(
                        FindingReference(
                            sceneNumber: jsPrefix(number, 40), heading: jsPrefix(heading, 300),
                            quote: jsPrefix(quote, 500)))
                }
            }
            return Finding(
                id: jsPrefix(id, 100), type: type, severity: severity,
                description: jsPrefix(description, 4_000), references: references,
                suggestion: item.string("suggestion").map { jsPrefix($0, 4_000) } ?? "", status: status)
        }
    }
}

/// The result of one analysis (coherence, repetitions, one character's voice).
public struct FindingsState: Equatable, Sendable {
    public var items: [Finding]
    /// Epoch milliseconds.
    public var analyzedAt: Double?
    public var extra: OrderedMap<JSONValue>

    public init(items: [Finding] = [], analyzedAt: Double? = nil, extra: OrderedMap<JSONValue> = OrderedMap()) {
        self.items = items
        self.analyzedAt = analyzedAt
        self.extra = extra
    }

    static let known = ["items", "analyzedAt"]

    /// appdata checks `Number.isFinite` for the two global analyses and only `typeof === 'number'`
    /// for a character's voice analysis; an infinite value is written as `null` by
    /// `JSON.stringify`, so reading it as "absent" is indistinguishable once serialised (Q11).
    static func parse(_ value: JSONValue?) -> FindingsState {
        let rec = Rec(value)
        return FindingsState(
            items: Finding.parseList(rec["items"]),
            analyzedAt: rec.finite("analyzedAt"),
            extra: rec.extra(known: known))
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [("items", .array(items.map { $0.toJSON() })), ("analyzedAt", jsonOptionalNumber(analyzedAt))],
            extra: extra)
    }
}

public struct SidebarState: Equatable, Sendable {
    public var visible = true
    public var activeTab = SidebarTab.structure
    /// 220...480.
    public var width = 280
    /// At most 200 characters.
    public var filter = ""
    public var showSynopses = true
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["visible", "activeTab", "width", "filter", "showSynopses"]

    static func parse(_ value: JSONValue?) -> SidebarState {
        let rec = Rec(value)
        var s = SidebarState()
        if let v = rec.bool("visible") { s.visible = v }
        if let t = rec.string("activeTab").flatMap(SidebarTab.init(rawValue:)) { s.activeTab = t }
        s.width = clampedInt(rec.number("width"), fallback: 280, min: 220, max: 480)
        if let f = rec.string("filter") { s.filter = jsPrefix(f, 200) }
        if let v = rec.bool("showSynopses") { s.showSynopses = v }
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("visible", .bool(visible)), ("activeTab", .string(activeTab.rawValue)),
                ("width", jsonNumber(width)), ("filter", .string(filter)),
                ("showSynopses", .bool(showSynopses)),
            ], extra: extra)
    }
}

public struct PreviewState: Equatable, Sendable {
    public var visible = true
    /// 240...760.
    public var width = 320
    public var syncScroll = false
    public var activeTab = PreviewTab.statistics
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["visible", "width", "syncScroll", "activeTab"]

    static func parse(_ value: JSONValue?) -> PreviewState {
        let rec = Rec(value)
        var s = PreviewState()
        if let v = rec.bool("visible") { s.visible = v }
        s.width = clampedInt(rec.number("width"), fallback: 320, min: 240, max: 760)
        if let v = rec.bool("syncScroll") { s.syncScroll = v }
        // `inconsistencies` is a retired tab: it reads as the default, which is `statistics`.
        if let t = rec.string("activeTab").flatMap(PreviewTab.init(rawValue:)) { s.activeTab = t }
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("visible", .bool(visible)), ("width", jsonNumber(width)),
                ("syncScroll", .bool(syncScroll)), ("activeTab", .string(activeTab.rawValue)),
            ], extra: extra)
    }
}

public struct TimelineState: Equatable, Sendable {
    public var visible = true
    public var uniformWidth = false
    public var colorMode = TimelineColourMode.intExt
    /// 0.5...2.5, in steps of 0.01.
    public var zoom = 1.0
    /// What the rows under the scenes show; default characters.
    public var lanes = TimelineLanesChoice.characters
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["visible", "uniformWidth", "colorMode", "zoom", "lanes"]

    static func parse(_ value: JSONValue?) -> TimelineState {
        let rec = Rec(value)
        var s = TimelineState()
        if let v = rec.bool("visible") { s.visible = v }
        if let v = rec.bool("uniformWidth") { s.uniformWidth = v }
        if let m = rec.string("colorMode").flatMap(TimelineColourMode.init(rawValue:)) { s.colorMode = m }
        if let zoom = rec.finite("zoom") {
            s.zoom = Double(clampedInt(zoom * 100, fallback: 100, min: 50, max: 250)) / 100
        }
        if let l = rec.string("lanes").flatMap(TimelineLanesChoice.init(rawValue:)) { s.lanes = l }
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("visible", .bool(visible)), ("uniformWidth", .bool(uniformWidth)),
                ("colorMode", .string(colorMode.rawValue)), ("zoom", .number(zoom)),
                ("lanes", .string(lanes.rawValue)),
            ], extra: extra)
    }
}

public struct CorkboardState: Equatable, Sendable {
    public var visible = false
    public var colorMode = CorkboardColourMode.intExt
    /// 180...420.
    public var cardWidth = 240
    /// Board grouping; default act.
    public var grouping = CorkboardGrouping.act
    /// The Board's filter text; at most 200 characters.
    public var filter = ""
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["visible", "colorMode", "cardWidth", "grouping", "filter"]

    static func parse(_ value: JSONValue?) -> CorkboardState {
        let rec = Rec(value)
        var s = CorkboardState()
        if let v = rec.bool("visible") { s.visible = v }
        if let m = rec.string("colorMode").flatMap(CorkboardColourMode.init(rawValue:)) { s.colorMode = m }
        s.cardWidth = clampedInt(rec.number("cardWidth"), fallback: 240, min: 180, max: 420)
        if let g = rec.string("grouping").flatMap(CorkboardGrouping.init(rawValue:)) { s.grouping = g }
        if let f = rec.string("filter") { s.filter = jsPrefix(f, 200) }
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("visible", .bool(visible)), ("colorMode", .string(colorMode.rawValue)),
                ("cardWidth", jsonNumber(cardWidth)), ("grouping", .string(grouping.rawValue)),
                ("filter", .string(filter)),
            ], extra: extra)
    }
}

/// Where a locked screenplay stands: the version it is compared against, and the colour of the
/// revision being written.
public struct RevisionState: Equatable, Sendable {
    /// The version (`versions/index.json`) holding the locked draft; nil while not locked.
    public var versionId: String?
    /// Epoch milliseconds; only meaningful with a `versionId`.
    public var lockedAt: Double?
    public var colour = RevisionColour.blue
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["versionId", "lockedAt", "colour"]

    /// The shared reading of the revision object. `idKey` is `snapshotId` in the Electron file.
    static func parse(_ value: JSONValue?, idKey: String) -> (id: String?, lockedAt: Double?, colour: RevisionColour) {
        let rec = Rec(value)
        var id: String?
        var lockedAt: Double?
        // A reference that is not an id is no reference at all: the screenplay reads as unlocked.
        if let candidate = rec.string(idKey), isCompanionId(candidate) {
            id = candidate
            lockedAt = rec.finite("lockedAt")
        }
        let colour = rec.string("colour").flatMap(RevisionColour.init(rawValue:)) ?? .blue
        return (id, lockedAt, colour)
    }

    static func parse(_ value: JSONValue?) -> RevisionState {
        let shared = parse(value, idKey: "versionId")
        var s = RevisionState()
        s.versionId = shared.id
        s.lockedAt = shared.lockedAt
        s.colour = shared.colour
        s.extra = Rec(value).extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("versionId", versionId.map { .string($0) } ?? .null),
                ("lockedAt", jsonOptionalNumber(lockedAt)), ("colour", .string(colour.rawValue)),
            ], extra: extra)
    }
}

public struct RewriteState: Equatable, Sendable {
    public var lastTone = RewriteTone.neutral
    /// At most 500 characters.
    public var customStyle = ""
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["lastTone", "customStyle"]

    static func parse(_ value: JSONValue?) -> RewriteState {
        let rec = Rec(value)
        var s = RewriteState()
        if let t = rec.string("lastTone").flatMap(RewriteTone.init(rawValue:)) { s.lastTone = t }
        if let c = rec.string("customStyle") { s.customStyle = jsPrefix(c, 500) }
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [("lastTone", .string(lastTone.rawValue)), ("customStyle", .string(customStyle))], extra: extra)
    }
}

/// Everything the assistant remembers about one script.
public struct AssistantState: Equatable, Sendable {
    public var rewrite = RewriteState()
    public var inconsistencies = FindingsState()
    /// Voice analyses keyed by character name (at most 300, names at most 200 characters).
    public var voiceConsistency = OrderedMap<FindingsState>()
    public var repetitions = FindingsState()
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["rewrite", "inconsistencies", "voiceConsistency", "repetitions"]
    static let maxVoices = 300

    static func parse(
        rewrite: JSONValue?, inconsistencies: JSONValue?, voiceConsistency: JSONValue?,
        repetitions: JSONValue?
    ) -> AssistantState {
        var s = AssistantState()
        s.rewrite = RewriteState.parse(rewrite)
        s.inconsistencies = FindingsState.parse(inconsistencies)
        s.repetitions = FindingsState.parse(repetitions)
        if let voices = voiceConsistency, isObjectLike(voices) {
            for (character, value) in jsEntries(voices).prefix(maxVoices) {
                guard isObjectLike(value) else { continue }
                let name = jsPrefix(character, 200)
                if name.isEmpty { continue }
                // `result[name] = ...` with the name `__proto__` sets a prototype in the
                // TypeScript, not a key: the entry is lost there (Q12).
                if exactlyEqual(name, "__proto__") { continue }
                s.voiceConsistency[name] = FindingsState.parse(value)
            }
        }
        return s
    }

    static func parse(_ value: JSONValue?) -> AssistantState {
        let rec = Rec(value)
        var s = parse(
            rewrite: rec["rewrite"], inconsistencies: rec["inconsistencies"],
            voiceConsistency: rec["voiceConsistency"], repetitions: rec["repetitions"])
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        var voices = OrderedMap<JSONValue>()
        for (name, state) in voiceConsistency.entries { voices[name] = state.toJSON() }
        return jsonObject(
            [
                ("rewrite", rewrite.toJSON()), ("inconsistencies", inconsistencies.toJSON()),
                ("voiceConsistency", .object(voices)), ("repetitions", repetitions.toJSON()),
            ], extra: extra)
    }
}

/// Where the panels of the window stand for this script.
public struct ViewState: Equatable, Sendable {
    public var sidebar = SidebarState()
    public var preview = PreviewState()
    public var timeline = TimelineState()
    public var corkboard = CorkboardState()
    public var extra = OrderedMap<JSONValue>()
    public init() {}

    static let known = ["sidebar", "preview", "timeline", "corkboard"]

    static func parse(_ value: JSONValue?) -> ViewState {
        let rec = Rec(value)
        var s = ViewState()
        s.sidebar = SidebarState.parse(rec["sidebar"])
        s.preview = PreviewState.parse(rec["preview"])
        s.timeline = TimelineState.parse(rec["timeline"])
        s.corkboard = CorkboardState.parse(rec["corkboard"])
        s.extra = rec.extra(known: known)
        return s
    }

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("sidebar", sidebar.toJSON()), ("preview", preview.toJSON()),
                ("timeline", timeline.toJSON()), ("corkboard", corkboard.toJSON()),
            ], extra: extra)
    }
}

/// `script.json` (companion format 2; read from `project.json` of format 1, the schema is the same).
public struct ScriptFile: Equatable, Sendable, Codable {
    public var view = ViewState()
    public var revision = RevisionState()
    public var assistant = AssistantState()
    /// `reading.voices`: the reading voices of who has no sheet, by character name ("" = the narrator), then by speech
    /// provider. Absent from the file until one is chosen.
    public var readingVoices = OrderedMap<OrderedMap<String>>()
    /// Fields of `reading` this version does not know, kept verbatim.
    public var readingExtra = OrderedMap<JSONValue>()
    /// Fields of the root this version does not know, kept verbatim.
    public var extra = OrderedMap<JSONValue>()

    public init() {}

    static let known = ["format", "view", "revision", "assistant", "reading"]
    static let maxReadingNames = 300

    /// Reads and sanitises a file. Throws `CompanionError`: a newer `format` is refused (the
    /// caller opens the project read-only), an unreadable file is the caller's to report.
    public init(decoding text: String) throws {
        let root = Rec(map: try companionRoot(text))
        view = ViewState.parse(root["view"])
        revision = RevisionState.parse(root["revision"])
        assistant = AssistantState.parse(root["assistant"])
        let reading = Rec(root["reading"])
        for (name, value) in (reading["voices"]?.objectValue ?? OrderedMap()).entries {
            let voices = parseReadingVoices(value)
            if readingVoices.count < Self.maxReadingNames, name.utf16.count <= 200, !voices.isEmpty { readingVoices[name] = voices }
        }
        readingExtra = reading.extra(known: ["voices"])
        extra = root.extra(known: Self.known)
    }

    public func toJSON() -> JSONValue {
        var pairs: [(String, JSONValue)] = [
            ("format", jsonNumber(companionFormatVersion)), ("view", view.toJSON()),
            ("revision", revision.toJSON()), ("assistant", assistant.toJSON()),
        ]
        if !readingVoices.isEmpty || !readingExtra.isEmpty {
            var voices = OrderedMap<JSONValue>()
            for (name, chosen) in readingVoices.entries { voices[name] = readingVoicesJSON(chosen) }
            let reading: [(String, JSONValue)] = readingVoices.isEmpty ? [] : [("voices", .object(voices))]
            pairs.append(("reading", jsonObject(reading, extra: readingExtra)))
        }
        return jsonObject(pairs, extra: extra)
    }

    /// Sorted keys, two-space indentation, trailing newline.
    public func encoded() -> String { toJSON().encoded() }

    public init(from decoder: any Decoder) throws {
        let value = try JSONValue(from: decoder)
        try self.init(decoding: value.encoded())
    }

    public func encode(to encoder: any Encoder) throws { try toJSON().encode(to: encoder) }
}

func map(_ pairs: [(String, JSONValue)]) -> OrderedMap<JSONValue> {
    var m = OrderedMap<JSONValue>()
    for (key, value) in pairs { m[key] = value }
    return m
}
