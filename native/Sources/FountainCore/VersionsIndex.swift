import Foundation

// `versions/index.json` of the companion folder (docs/FORMAT.md) and the naming of the version
// files. Rules of `src/shared/snapshots/index.ts`: the index is a cache of the `.fountain` files
// beside it, never the only record of a version.

public let maxVersions = 50
public let maxVersionNameLength = 120

/// What a version costs to list without reading its file.
public struct VersionStats: Equatable, Sendable {
    public var bytes: Double
    public var lines: Double
    public var scenes: Double

    public init(bytes: Double = 0, lines: Double = 0, scenes: Double = 0) {
        self.bytes = bytes
        self.lines = lines
        self.scenes = scenes
    }
}

/// One saved version of the screenplay.
public struct VersionEntry: Equatable, Sendable {
    public var id: String
    public var name: String
    /// Creation time, epoch milliseconds, at least 1.
    public var date: Double
    /// File name inside `versions/`: no separator, no `..`, no leading dot, ends with `.fountain`.
    public var file: String
    public var stats: VersionStats
    /// Fields of the entry this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(
        id: String, name: String, date: Double, file: String, stats: VersionStats = VersionStats(),
        extra: OrderedMap<JSONValue> = OrderedMap()
    ) {
        self.id = id
        self.name = name
        self.date = date
        self.file = file
        self.stats = stats
        self.extra = extra
    }

    static let known = ["id", "name", "date", "file", "stats"]
    static let knownStats = ["bytes", "lines", "scenes"]

    func toJSON() -> JSONValue {
        jsonObject(
            [
                ("id", .string(id)), ("name", .string(name)), ("date", .number(date)),
                ("file", .string(file)),
                (
                    "stats",
                    .object(
                        map([
                            ("bytes", .number(stats.bytes)), ("lines", .number(stats.lines)),
                            ("scenes", .number(stats.scenes)),
                        ]))
                ),
            ], extra: extra)
    }
}

/// `sanitizeSnapshotName`: a string, whitespace collapsed, trimmed, at most 120 units; the
/// fallback when nothing is left.
public func sanitizeVersionName(_ value: JSONValue?, fallback: String) -> String {
    guard let text = value?.stringValue else { return fallback }
    // `.trim()` runs before `.slice`: a cut can leave a trailing space (replicated).
    let trimmed = jsPrefix(collapseSpaces(text), maxVersionNameLength)
    return trimmed.isEmpty ? fallback : trimmed
}

/// `positiveInteger`: negative or not finite -> 0, otherwise floored.
func nonNegativeInteger(_ value: Double?) -> Double {
    guard let value, value.isFinite, !(value < 0) else { return 0 }
    return value.rounded(.down)
}

/// A file name that stays inside `versions/` (also used for `bible/` pictures): not empty, no
/// separator, no NUL, no `..`, no leading dot.
public func isContainedFileName(_ name: String) -> Bool {
    let u = Array(name.utf8)
    if u.isEmpty || u.count > 255 { return false }
    if u.contains(0x2F) || u.contains(0x5C) || u.contains(0x00) { return false }
    if u.first == 0x2E { return false }
    return indexOf(Units(name.utf16), Units("..".utf16)) == -1
}

/// What the reading of a versions index dropped (importer report).
struct VersionReadNotes {
    var droppedEntries = 0
    var unknownFields: [String] = []
}

/// The shared reading of the list of versions. `read` turns one candidate into an entry.
func parseVersionEntries(
    _ value: JSONValue, notes: inout VersionReadNotes, read: (Rec, Int) -> VersionEntry?
) -> [VersionEntry] {
    guard let raw = value.arrayValue else { return [] }
    notes.droppedEntries += max(0, raw.count - maxVersions)
    var seen = Set<ExactString>()
    var entries: [VersionEntry] = []
    for (position, candidate) in raw.prefix(maxVersions).enumerated() {
        guard isObjectLike(candidate), let entry = read(Rec(candidate), position) else {
            notes.droppedEntries += 1
            continue
        }
        guard seen.insert(ExactString(value: entry.id)).inserted else { notes.droppedEntries += 1; continue }
        entries.append(entry)
    }
    // Newest first; `Array.sort` is stable.
    return stableSorted(entries) { l, r in
        let d = r.date - l.date
        return d < 0 ? -1 : (d > 0 ? 1 : 0)
    }
}

/// `versions/index.json`.
public struct VersionsIndex: Equatable, Sendable, Codable {
    /// Newest first, at most 50.
    public var versions: [VersionEntry]
    /// Fields of the root this version does not know, kept verbatim.
    public var extra: OrderedMap<JSONValue>

    public init(versions: [VersionEntry] = [], extra: OrderedMap<JSONValue> = OrderedMap()) {
        self.versions = versions
        self.extra = extra
    }

    static let known = ["format", "versions"]

    /// Reads and sanitises an index. A missing `versions` array throws
    /// `CompanionError.invalidSchema` (the index is damaged and must be repaired from the files,
    /// FORMAT.md); malformed entries are dropped, repairable numbers are repaired, an entry whose
    /// `file` is not a contained `.fountain` name is dropped (its file is then an orphan the
    /// repair finds again).
    public init(decoding text: String) throws {
        let root = Rec(map: try companionRoot(text))
        guard let list = root["versions"], list.arrayValue != nil else { throw CompanionError.invalidSchema }
        var notes = VersionReadNotes()
        versions = parseVersionEntries(list, notes: &notes) { rec, _ in
            guard let id = rec.string("id"), isCompanionId(id) else { return nil }
            let date = nonNegativeInteger(rec.number("date"))
            if date == 0 { return nil }
            guard let file = rec.string("file"), isContainedFileName(file),
                file.hasSuffix(".fountain")
            else { return nil }
            let stats = Rec(rec["stats"])
            return VersionEntry(
                id: id, name: sanitizeVersionName(rec["name"], fallback: "Untitled version"),
                date: date, file: file,
                stats: VersionStats(
                    bytes: nonNegativeInteger(stats.number("bytes")),
                    lines: nonNegativeInteger(stats.number("lines")),
                    scenes: nonNegativeInteger(stats.number("scenes"))),
                extra: rec.extra(known: VersionEntry.known))
        }
        extra = root.extra(known: Self.known)
    }

    public func toJSON() -> JSONValue {
        jsonObject(
            [("format", jsonNumber(companionFormatVersion)), ("versions", .array(versions.map { $0.toJSON() }))],
            extra: extra)
    }

    public func encoded() -> String { toJSON().encoded() }

    public init(from decoder: any Decoder) throws {
        let value = try JSONValue(from: decoder)
        try self.init(decoding: value.encoded())
    }

    public func encode(to encoder: any Encoder) throws { try toJSON().encode(to: encoder) }
}

// MARK: File names

/// How a version file is named: `<yyyyMMdd-HHmm>-<slug>-<id>.fountain`, the stamp in local time.
/// The Electron build used the same scheme, so its files keep their names when imported.
public struct VersionNaming: Sendable {
    /// The slug of a name that has no usable character (`instantane` in the Electron files).
    public var fallbackSlug: String
    public var timeZone: TimeZone

    public init(fallbackSlug: String = "version", timeZone: TimeZone = .current) {
        self.fallbackSlug = fallbackSlug
        self.timeZone = timeZone
    }

    /// The naming of the Electron build: French fallback slug.
    public static func electron(timeZone: TimeZone = .current) -> VersionNaming {
        VersionNaming(fallbackSlug: "instantane", timeZone: timeZone)
    }

    /// `snapshotSlug`: a containment boundary, not a cosmetic transform. Accents folded, lower
    /// case, every other run folded to one hyphen, hyphens trimmed, at most 48 characters.
    public func slug(_ name: String) -> String {
        var out = ""
        var pendingHyphen = false
        for scalar in foldDiacritics(name).lowercased().unicodeScalars {
            if (scalar.value >= 0x61 && scalar.value <= 0x7A) || (scalar.value >= 0x30 && scalar.value <= 0x39) {
                if pendingHyphen && !out.isEmpty { out.append("-") }
                pendingHyphen = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingHyphen = true
            }
        }
        let slug = String(out.prefix(48))
        // `.slice(0, 48)` can leave a trailing hyphen: kept, like the TypeScript.
        return slug.isEmpty ? fallbackSlug : slug
    }

    /// `snapshotStamp`: `20260730-1912` in the naming's time zone.
    public func stamp(_ createdAt: Double) -> String {
        guard let parts = localParts(createdAt) else { return "NaNNaNNaN-NaNNaN" }
        func pad(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return "\(parts.year)\(pad(parts.month))\(pad(parts.day))-\(pad(parts.hour))\(pad(parts.minute))"
    }

    private func localParts(_ createdAt: Double) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int)? {
        guard createdAt.isFinite, abs(createdAt) <= 8.64e15 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: createdAt / 1000))
        guard let y = c.year, let mo = c.month, let d = c.day, let h = c.hour, let mi = c.minute else { return nil }
        return (y, mo, d, h, mi)
    }

    /// `snapshotFileName`. Never contains a path separator.
    public func fileName(id: String, name: String, createdAt: Double) -> String {
        "\(stamp(createdAt))-\(slug(name))-\(id).fountain"
    }

    /// `createdAtFromSnapshotStamp`: minute precision, nil when the stamp would not round-trip
    /// (impossible date, DST gap).
    public func createdAt(fromStamp stamp: String) -> Double? {
        let u = Array(stamp.utf8)
        guard u.count == 13, u[8] == 0x2D else { return nil }
        let digits = Array(u[0..<8]) + Array(u[9..<13])
        guard digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        func number(_ range: Range<Int>) -> Int { digits[range].reduce(0) { $0 * 10 + Int($1 - 0x30) } }
        let year = number(0..<4)
        // `new Date(year, ...)` reads 0...99 as 1900...1999: such a stamp never round-trips.
        guard year >= 100 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.year = year
        components.month = number(4..<6)
        components.day = number(6..<8)
        components.hour = number(8..<10)
        components.minute = number(10..<12)
        components.second = 0
        guard let date = calendar.date(from: components) else { return nil }
        let ms = (date.timeIntervalSince1970 * 1000).rounded()
        return self.stamp(ms) == stamp ? ms : nil
    }

    /// What a file name demonstrates about its version (`parseSnapshotFileName`): nil when the
    /// identity cannot be proven from the name.
    public func parse(fileName: String) -> (id: String, name: String, createdAt: Double)? {
        let u = Units(fileName.utf16)
        if u.contains(0x2F) || u.contains(0x5C) || u.contains(0) { return nil }
        let suffix = Units(".fountain".utf16)
        guard u.count > suffix.count, Array(u.suffix(suffix.count)) == suffix else { return nil }
        if u.first == 0x2E { return nil }
        let base = Array(u.dropLast(suffix.count))

        // `/-(snap-[A-Za-z0-9_-]{1,75})$/`: the leftmost hyphen that starts such a tail.
        let marker = Units("-snap-".utf16)
        func isIdUnit(_ c: UInt16) -> Bool {
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x2D
        }
        var start = -1
        var p = 0
        while p + marker.count < base.count {
            if base[p] == 0x2D, startsWith(base, marker, at: p) {
                let rest = base[(p + marker.count)...]
                if rest.count >= 1, rest.count <= 75, rest.allSatisfy(isIdUnit) {
                    start = p
                    break
                }
            }
            p += 1
        }
        guard start >= 0 else { return nil }
        let id = decode(Array(base[(start + 1)...]))
        guard isCompanionId(id) else { return nil }

        // `/^(\d{8}-\d{4})-(.+)$/`
        let prefix = Array(base[0..<start])
        guard prefix.count >= 15 else { return nil }
        let stampUnits = Array(prefix[0..<13])
        guard prefix[13] == 0x2D else { return nil }
        let slugUnits = Array(prefix[14...])
        if slugUnits.contains(where: isJSLineTerminator) { return nil }
        let stamp = decode(stampUnits)
        guard stampUnits.enumerated().allSatisfy({ $0.offset == 8 ? $0.element == 0x2D : ($0.element >= 0x30 && $0.element <= 0x39) })
        else { return nil }
        let slug = decode(slugUnits)
        if slugUnits.first == 0x2E || indexOf(slugUnits, Units("..".utf16)) != -1 { return nil }
        guard let created = createdAt(fromStamp: stamp) else { return nil }

        let spaced = decode(slugUnits.map { $0 == 0x2D ? 0x20 : $0 })
        let fromSpaces = sanitizeVersionName(.string(spaced), fallback: slug)
        let name: String
        if exactlyEqual(self.slug(fromSpaces), slug) {
            name = fromSpaces
        } else if exactlyEqual(self.slug(slug), slug) {
            name = slug
        } else {
            return nil
        }
        guard exactlyEqual(self.fileName(id: id, name: name, createdAt: created), fileName) else { return nil }
        return (id, name, created)
    }
}
