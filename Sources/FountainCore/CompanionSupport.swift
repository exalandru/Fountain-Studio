import Foundation

// Shared plumbing of the companion-folder codecs (docs/FORMAT.md): the `format` gate, a JS-like
// view of a JSON object, and the sanitising primitives of the TypeScript sanitizers
// (src/shared/{appdata,bible,snapshots}/index.ts).

/// The current major version of the script companion's JSON files (`script.json`, `versions/index.json`).
/// Format 2 renamed `project.json` to `script.json` (D-G); format 1 files still read and are written as 2
/// at the next change of that file. `bible.json` has its own `bibleFormatVersion`.
public let companionFormatVersion = 2

/// Why a companion file could not be read.
public enum CompanionError: Error, Equatable, Sendable {
    /// Not JSON, or not a JSON object.
    case unreadable
    /// `format` is missing, not an integer, or below 1.
    case invalidFormat
    /// The file was written by a newer major version: the app must open it read-only and never
    /// rewrite it. Carries the version found.
    case newerFormat(Int)
    /// The file's own structure is damaged (`versions/index.json` without its `versions` array):
    /// it is rebuilt from the files beside it, never trusted.
    case invalidSchema
}

/// Parses `text`, checks the `format` gate against `current` (the major version of the file being
/// read: each file kind has its own) and returns the root object.
func companionRoot(_ text: String, current: Int = companionFormatVersion) throws -> OrderedMap<JSONValue> {
    guard let value = try? JSONValue.parse(text), let root = value.objectValue else {
        throw CompanionError.unreadable
    }
    guard let format = root["format"]?.numberValue, format.isFinite, format >= 1,
        format == format.rounded(.towardZero)
    else { throw CompanionError.invalidFormat }
    if format > Double(current) {
        throw CompanionError.newerFormat(format >= Double(Int.max) ? Int.max : Int(format))
    }
    return root
}

/// A JSON object as the TypeScript code reads one: anything that is not an object (and an array,
/// whose named properties are all `undefined`) reads as an object without keys.
struct Rec {
    let map: OrderedMap<JSONValue>

    init(_ value: JSONValue?) { map = value?.objectValue ?? OrderedMap() }
    init(map: OrderedMap<JSONValue>) { self.map = map }

    subscript(key: String) -> JSONValue? { map[key] }

    func bool(_ key: String) -> Bool? { map[key]?.boolValue }
    func string(_ key: String) -> String? { map[key]?.stringValue }
    /// `typeof value === 'number'`.
    func number(_ key: String) -> Double? { map[key]?.numberValue }
    /// `typeof value === 'number' && Number.isFinite(value)`.
    func finite(_ key: String) -> Double? {
        guard let d = map[key]?.numberValue, d.isFinite else { return nil }
        return d
    }

    /// Every field the schema does not know: kept verbatim (FORMAT.md, unknown fields).
    func extra(known: [String]) -> OrderedMap<JSONValue> {
        var out = OrderedMap<JSONValue>()
        for (key, value) in map.entries where !known.contains(where: { exactlyEqual($0, key) }) {
            out[key] = value
        }
        return out
    }
}

/// `typeof value === 'object' && value !== null` (arrays included).
func isObjectLike(_ value: JSONValue?) -> Bool {
    switch value {
    case .object, .array: return true
    default: return false
    }
}

/// `Object.entries(value)`: integer-like keys first, ascending, then the others in insertion
/// order; an array yields its indexes.
func jsEntries(_ value: JSONValue) -> [(key: String, value: JSONValue)] {
    switch value {
    case .array(let items):
        return items.enumerated().map { (key: String($0.offset), value: $0.element) }
    case .object(let map):
        var indexed: [(UInt32, String, JSONValue)] = []
        var named: [(key: String, value: JSONValue)] = []
        for (key, v) in map.entries {
            if let n = arrayIndex(key) { indexed.append((n, key, v)) } else { named.append((key: key, value: v)) }
        }
        indexed.sort { $0.0 < $1.0 }
        return indexed.map { (key: $0.1, value: $0.2) } + named
    default:
        return []
    }
}

/// A canonical array index: "0" or digits without a leading zero, at most 2^32 - 2.
private func arrayIndex(_ key: String) -> UInt32? {
    let u = Array(key.utf8)
    guard !u.isEmpty, u.count <= 10, u.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
    if u.count > 1 && u[0] == 0x30 { return nil }
    guard let n = UInt64(key), n <= 4_294_967_294 else { return nil }
    return UInt32(n)
}

// MARK: Sanitising primitives

/// `clamp` of appdata: not a finite number -> the fallback; else rounded (Math.round) and bounded.
func clampedInt(_ value: Double?, fallback: Int, min lo: Int, max hi: Int) -> Int {
    guard let value, value.isFinite else { return fallback }
    return Int(min(Double(hi), max(Double(lo), jsRound(value))))
}

/// `string.slice(0, count)`: UTF-16 code units. A cut inside a surrogate pair cannot be held by a
/// Swift `String`: it reads back as U+FFFD (docs/PARITY-QUIRKS.md).
func jsPrefix(_ text: String, _ count: Int) -> String {
    let u = text.utf16
    if u.count <= count { return text }
    return decode(Array(u.prefix(count)))
}

/// `value.replace(/\s+/g, ' ').trim()`.
func collapseSpaces(_ text: String) -> String {
    var out = Units()
    var inSpace = false
    for unit in text.utf16 {
        if isJSSpace(unit) {
            inSpace = true
        } else {
            if inSpace { out.append(0x20) }
            inSpace = false
            out.append(unit)
        }
    }
    if inSpace { out.append(0x20) }
    return decode(jsTrim(out))
}

/// `/^[A-Za-z0-9_-]{1,80}$/`: bible and snapshot identifiers.
public func isCompanionId(_ value: String?) -> Bool {
    guard let value else { return false }
    let u = Array(value.utf8)
    guard !u.isEmpty, u.count <= 80 else { return false }
    return u.allSatisfy {
        ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
            || $0 == 0x5F || $0 == 0x2D
    }
}

/// Number written like the TypeScript wrote it (an integer count as a JSON number).
func jsonNumber(_ value: Int) -> JSONValue { .number(Double(value)) }

func jsonOptionalNumber(_ value: Double?) -> JSONValue { value.map { .number($0) } ?? .null }

func jsonObject(_ pairs: [(String, JSONValue)], extra: OrderedMap<JSONValue>) -> JSONValue {
    var map = extra
    for (key, value) in pairs { map[key] = value }
    return .object(map)
}
