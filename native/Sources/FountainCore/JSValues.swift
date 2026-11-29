import Foundation

// ECMAScript value semantics the derived models rely on: Number -> String, String -> Number,
// Math.round, localeCompare, a stable sort and JSON.stringify. Replicated so output equals the
// frozen TypeScript's byte for byte (invariant I1).

/// `Math.round`: nearest integer, ties toward +Infinity.
func jsRound(_ x: Double) -> Double {
    if !x.isFinite { return x }
    let f = x.rounded(.down)
    return x - f >= 0.5 ? f + 1 : f
}

/// `String(number)`: the ECMAScript Number::toString algorithm over the shortest round-trip digits.
public func jsNumberString(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    if value == 0 { return "0" }
    if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
    if value < 0 { return "-" + jsNumberString(-value) }

    // Swift's description is the shortest round-trip form ("123.45", "1e-05", "1.5e+20").
    let description = "\(value)"
    var mantissa = description
    var exponent = 0
    if let e = description.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        mantissa = String(description[description.startIndex..<e])
        exponent = Int(description[description.index(after: e)...].replacingOccurrences(of: "+", with: "")) ?? 0
    }
    var pointPosition = mantissa.count
    var digits = ""
    if let dot = mantissa.firstIndex(of: ".") {
        pointPosition = mantissa.distance(from: mantissa.startIndex, to: dot)
        digits = mantissa.replacingOccurrences(of: ".", with: "")
    } else {
        digits = mantissa
    }
    var n = pointPosition + exponent
    while digits.hasPrefix("0") && digits.count > 1 {
        digits.removeFirst()
        n -= 1
    }
    while digits.hasSuffix("0") && digits.count > 1 { digits.removeLast() }
    let k = digits.count

    if k <= n && n <= 21 { return digits + String(repeating: "0", count: n - k) }
    if 0 < n && n <= 21 {
        let split = digits.index(digits.startIndex, offsetBy: n)
        return digits[digits.startIndex..<split] + "." + digits[split...]
    }
    if -6 < n && n <= 0 { return "0." + String(repeating: "0", count: -n) + digits }
    let e = n - 1
    let sign = e < 0 ? "-" : "+"
    let head = String(digits.first!)
    let tail = digits.dropFirst()
    return head + (tail.isEmpty ? "" : "." + tail) + "e" + sign + String(abs(e))
}

/// `Number(string)` (StringToNumber): NaN when the text is not a numeric literal.
public func jsParseNumber(_ text: String) -> Double {
    let u = jsTrim(units(text))
    if u.isEmpty { return 0 }
    let s = decode(u)
    switch s {
    case "Infinity", "+Infinity": return .infinity
    case "-Infinity": return -.infinity
    default: break
    }
    let chars = Array(s.utf8)
    if chars.count > 2, chars[0] == 0x30 {
        let radix: Int?
        switch chars[1] {
        case 0x78, 0x58: radix = 16
        case 0x6F, 0x4F: radix = 8
        case 0x62, 0x42: radix = 2
        default: radix = nil
        }
        if let radix {
            var value = 0.0
            for c in chars[2...] {
                guard let d = Int(String(UnicodeScalar(c)), radix: radix) else { return .nan }
                value = value * Double(radix) + Double(d)
            }
            return value
        }
    }
    // StrDecimalLiteral: [+-]? (digits [. digits?] | . digits) ([eE] [+-]? digits)?
    var i = 0
    if i < chars.count, chars[i] == 0x2B || chars[i] == 0x2D { i += 1 }
    func digits() -> Int {
        let start = i
        while i < chars.count, chars[i] >= 0x30, chars[i] <= 0x39 { i += 1 }
        return i - start
    }
    let intDigits = digits()
    var fracDigits = 0
    if i < chars.count, chars[i] == 0x2E {
        i += 1
        fracDigits = digits()
    }
    if intDigits == 0 && fracDigits == 0 { return .nan }
    if i < chars.count, chars[i] == 0x65 || chars[i] == 0x45 {
        i += 1
        if i < chars.count, chars[i] == 0x2B || chars[i] == 0x2D { i += 1 }
        if digits() == 0 { return .nan }
    }
    if i != chars.count { return .nan }
    return Double(s) ?? .nan
}

func jsIsInteger(_ x: Double) -> Bool { x.isFinite && x == x.rounded(.towardZero) }

/// `a.localeCompare(b)` with the default (en-US) ICU collation: -1, 0 or 1. Checked against Node
/// 25 / ICU 77 on a mixed set of 3 025 pairs (accents, case, punctuation, digits, Greek, CJK).
func jsLocaleCompare(_ a: String, _ b: String) -> Int {
    switch a.compare(b, options: [], range: nil, locale: collationLocale) {
    case .orderedAscending: return -1
    case .orderedDescending: return 1
    case .orderedSame: return 0
    }
}

private let collationLocale = Locale(identifier: "en_US")

/// `Array.prototype.sort` is stable; Swift's `sort` does not promise it. `compare` follows the JS
/// comparator convention (negative: first argument first).
func stableSorted<T>(_ items: [T], _ compare: (T, T) -> Int) -> [T] {
    let indexed = items.enumerated().map { ($0.offset, $0.element) }
    return indexed.sorted { l, r in
        let c = compare(l.1, r.1)
        return c != 0 ? c < 0 : l.0 < r.0
    }.map(\.1)
}

/// `value.toLocaleLowerCase()` in the default locale: full lower-case mapping plus the one
/// context rule of the Unicode default (final sigma).
func jsToLowerCase(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    var out = String.UnicodeScalarView()
    for (i, s) in scalars.enumerated() {
        if s.value == 0x3A3 {
            // Σ -> ς at the end of a word: preceded by a cased letter, not followed by one,
            // skipping case-ignorable characters.
            var before = i - 1
            while before >= 0, scalars[before].properties.isCaseIgnorable { before -= 1 }
            var after = i + 1
            while after < scalars.count, scalars[after].properties.isCaseIgnorable { after += 1 }
            let cased = before >= 0 && scalars[before].properties.isCased
            let followed = after < scalars.count && scalars[after].properties.isCased
            out.append(cased && !followed ? "\u{3C2}" : "\u{3C3}")
        } else {
            out.append(contentsOf: s.properties.lowercaseMapping.unicodeScalars)
        }
    }
    return String(out)
}

// MARK: JSON.stringify

/// A JSON value with ordered object keys, serialised like `JSON.stringify(value, null, indent)`.
indirect enum JSONOut {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONOut])
    case object([(String, JSONOut)])

    func stringified(indent: Int = 0) -> String {
        var out = ""
        write(&out, indent: indent, level: 0)
        return out
    }

    private func write(_ out: inout String, indent: Int, level: Int) {
        func newline(_ level: Int) {
            guard indent > 0 else { return }
            out += "\n" + String(repeating: " ", count: indent * level)
        }
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let d): out += d.isFinite ? jsNumberString(d) : "null"
        case .string(let s): out += jsonQuote(s)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            for (i, item) in items.enumerated() {
                if i > 0 { out += "," }
                newline(level + 1)
                item.write(&out, indent: indent, level: level + 1)
            }
            newline(level)
            out += "]"
        case .object(let pairs):
            if pairs.isEmpty { out += "{}"; return }
            out += "{"
            for (i, pair) in pairs.enumerated() {
                if i > 0 { out += "," }
                newline(level + 1)
                out += jsonQuote(pair.0) + (indent > 0 ? ": " : ":")
                pair.1.write(&out, indent: indent, level: level + 1)
            }
            newline(level)
            out += "}"
        }
    }
}

func jsonQuote(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
        switch u {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\u{08}": out += "\\b"
        case "\u{0C}": out += "\\f"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default:
            if u.value < 0x20 {
                out += "\\u" + String(format: "%04x", u.value)
            } else {
                out.unicodeScalars.append(u)
            }
        }
    }
    return out + "\""
}
