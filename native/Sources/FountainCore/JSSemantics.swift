import Foundation

// Helpers that reproduce the exact ECMAScript semantics the frozen TypeScript relies on
// (String.prototype.trim, `\s`, `\b`, `.`, \p{L}, toUpperCase, indexOf). The domain works on
// UTF-16 code units, like JS strings: offsets are therefore identical to JS string indices.
//
// Swift `String` equality is canonical equivalence, NOT code-unit equality: two strings
// that differ only by normalisation compare equal. Nothing in the domain compares `String`s
// with `==` where JS used `===`; it compares unit arrays, or goes through `ExactString`.

typealias Units = [UInt16]

/// JS WhiteSpace + LineTerminator: what `trim()` removes and what `\s` matches.
@inline(__always)
func isJSSpace(_ u: UInt16) -> Bool {
    switch u {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F,
        0x3000, 0xFEFF:
        return true
    default:
        return false
    }
}

/// Characters the regexp `.` (no `s` flag) does not match.
@inline(__always)
func isJSLineTerminator(_ u: UInt16) -> Bool {
    u == 0x0A || u == 0x0D || u == 0x2028 || u == 0x2029
}

/// `\w` of a regexp without the `u`+`i` flags: ASCII only.
@inline(__always)
func isASCIIWord(_ u: UInt16) -> Bool {
    (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F
}

/// `\b` at index `k` of `s`.
func isWordBoundary(_ s: Units, _ k: Int) -> Bool {
    let before = k > 0 && isASCIIWord(s[k - 1])
    let after = k < s.count && isASCIIWord(s[k])
    return before != after
}

func jsTrimBounds(_ u: Units) -> (start: Int, end: Int) {
    var start = 0
    var end = u.count
    while start < end, isJSSpace(u[start]) { start += 1 }
    while end > start, isJSSpace(u[end - 1]) { end -= 1 }
    return (start, end)
}

func jsTrim(_ u: Units) -> Units {
    let (s, e) = jsTrimBounds(u)
    return s == 0 && e == u.count ? u : Array(u[s..<e])
}

func jsTrimEnd(_ u: Units) -> Units {
    var end = u.count
    while end > 0, isJSSpace(u[end - 1]) { end -= 1 }
    return end == u.count ? u : Array(u[0..<end])
}

func isBlankUnits(_ u: Units, _ from: Int, _ to: Int) -> Bool {
    var i = from
    while i < to {
        if !isJSSpace(u[i]) { return false }
        i += 1
    }
    return true
}

@inline(__always)
func decode(_ u: Units) -> String { String(decoding: u, as: UTF16.self) }

@inline(__always)
func decode(_ u: ArraySlice<UInt16>) -> String { String(decoding: u, as: UTF16.self) }

@inline(__always)
func units(_ s: String) -> Units { Array(s.utf16) }

@inline(__always)
func ascii(_ c: Character) -> UInt16 { UInt16(c.asciiValue!) }

/// `haystack.indexOf(needle, from)`.
func indexOf(_ hay: Units, _ needle: Units, from: Int = 0) -> Int {
    let n = hay.count
    let m = needle.count
    var i = max(0, from)
    if m == 0 { return min(i, n) }
    if m > n { return -1 }
    let first = needle[0]
    let last = n - m
    while i <= last {
        if hay[i] == first {
            var k = 1
            while k < m, hay[i + k] == needle[k] { k += 1 }
            if k == m { return i }
        }
        i += 1
    }
    return -1
}

func startsWith(_ s: Units, _ prefix: Units, at: Int = 0) -> Bool {
    if at < 0 || at + prefix.count > s.count { return false }
    for k in 0..<prefix.count where s[at + k] != prefix[k] { return false }
    return true
}

/// Case-insensitive (ASCII only: a non-unicode `/i` regexp never maps a non-ASCII unit to ASCII).
@inline(__always)
func ciEquals(_ u: UInt16, _ upper: Character) -> Bool {
    let c = UInt16(upper.asciiValue!)
    return u == c || u == c | 0x20
}

func ciMatches(_ s: Units, at: Int, _ word: String) -> Bool {
    var k = at
    for c in word.unicodeScalars {
        if k >= s.count { return false }
        let w = UInt16(c.value)
        if c.value >= 0x41 && c.value <= 0x5A {
            if !(s[k] == w || s[k] == w | 0x20) { return false }
        } else if s[k] != w {
            return false
        }
        k += 1
    }
    return true
}

// MARK: Unicode properties

/// Decodes the scalar starting at `i`. Lone surrogates are returned as-is (`isScalar == false`),
/// as JS would see them; they are neither letters nor affected by case mapping.
@inline(__always)
func scalarAt(_ u: Units, _ i: Int) -> (value: UInt32, length: Int) {
    let a = u[i]
    if a >= 0xD800 && a <= 0xDBFF, i + 1 < u.count {
        let b = u[i + 1]
        if b >= 0xDC00 && b <= 0xDFFF {
            return (0x10000 + ((UInt32(a) - 0xD800) << 10) + (UInt32(b) - 0xDC00), 2)
        }
    }
    return (UInt32(a), 1)
}

/// `/\p{L}/u` for one scalar.
func isLetterScalar(_ v: UInt32) -> Bool {
    if v < 0x80 {
        let c = v | 0x20
        return c >= 0x61 && c <= 0x7A
    }
    guard let s = Unicode.Scalar(v) else { return false }
    switch s.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
        return true
    default:
        return false
    }
}

/// `/\p{N}/u` for one scalar.
func isNumberScalar(_ v: UInt32) -> Bool {
    if v < 0x80 { return v >= 0x30 && v <= 0x39 }
    guard let s = Unicode.Scalar(v) else { return false }
    switch s.properties.generalCategory {
    case .decimalNumber, .letterNumber, .otherNumber: return true
    default: return false
    }
}

/// Appends `toUpperCase()` of one scalar (full case mapping) to `out`.
func appendUpper(_ v: UInt32, to out: inout Units) {
    if v < 0x80 {
        out.append(UInt16(v >= 0x61 && v <= 0x7A ? v - 0x20 : v))
        return
    }
    guard let s = Unicode.Scalar(v) else {
        out.append(UInt16(truncatingIfNeeded: v))
        return
    }
    out.append(contentsOf: s.properties.uppercaseMapping.utf16)
}

func jsUppercased(_ u: Units) -> Units {
    var out = Units()
    out.reserveCapacity(u.count)
    var i = 0
    while i < u.count {
        let (v, len) = scalarAt(u, i)
        if len == 1 && v >= 0xD800 && v <= 0xDFFF {
            out.append(UInt16(v))
        } else {
            appendUpper(v, to: &out)
        }
        i += len
    }
    return out
}

func jsLowercased(_ u: Units) -> Units {
    var out = Units()
    out.reserveCapacity(u.count)
    var i = 0
    while i < u.count {
        let (v, len) = scalarAt(u, i)
        if v < 0x80 {
            out.append(UInt16(v >= 0x41 && v <= 0x5A ? v + 0x20 : v))
        } else if let s = Unicode.Scalar(v) {
            out.append(contentsOf: s.properties.lowercaseMapping.utf16)
        } else {
            out.append(UInt16(v))
        }
        i += len
    }
    return out
}

// MARK: Exact keys

/// A `String` compared and hashed by its UTF-8 bytes, i.e. by code points, like a JS Map key.
/// (A plain `Dictionary<String, _>` would merge "é" and "e\u{301}".)
struct ExactString: Hashable, Sendable {
    let value: String

    static func == (a: ExactString, b: ExactString) -> Bool {
        a.value.utf8.elementsEqual(b.value.utf8)
    }

    func hash(into hasher: inout Hasher) {
        for byte in value.utf8 { hasher.combine(byte) }
    }
}

/// Code-unit equality of two strings (what JS `===` means), unlike `String ==`.
public func exactlyEqual(_ a: String, _ b: String) -> Bool {
    a.utf16.elementsEqual(b.utf16)
}

/// A Map with JS semantics: insertion order, exact (code unit) keys, `set` on an existing key
/// replaces the value and keeps the original position.
public struct OrderedMap<Value: Sendable>: Sendable {
    public private(set) var keys: [String] = []
    public private(set) var values: [Value] = []
    private var index: [ExactString: Int] = [:]

    public init() {}

    public var count: Int { keys.count }
    public var isEmpty: Bool { keys.isEmpty }

    public subscript(key: String) -> Value? {
        get {
            guard let i = index[ExactString(value: key)] else { return nil }
            return values[i]
        }
        set {
            let k = ExactString(value: key)
            if let i = index[k] {
                if let newValue { values[i] = newValue } else { remove(at: i, key: k) }
            } else if let newValue {
                index[k] = keys.count
                keys.append(key)
                values.append(newValue)
            }
        }
    }

    public func contains(_ key: String) -> Bool { index[ExactString(value: key)] != nil }

    /// In-place mutation of an existing entry; returns false when the key is absent.
    @discardableResult
    public mutating func modify(_ key: String, _ body: (inout Value) -> Void) -> Bool {
        guard let i = index[ExactString(value: key)] else { return false }
        body(&values[i])
        return true
    }

    public var entries: [(key: String, value: Value)] {
        zip(keys, values).map { (key: $0, value: $1) }
    }

    private mutating func remove(at i: Int, key: ExactString) {
        keys.remove(at: i)
        values.remove(at: i)
        index[key] = nil
        for j in i..<keys.count { index[ExactString(value: keys[j])] = j }
    }
}
