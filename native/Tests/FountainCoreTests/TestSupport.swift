import Foundation
import Testing

import FountainCore

// MARK: Resources

enum Resources {
    static func directory(_ name: String) throws -> URL {
        let url = try #require(Bundle.module.resourceURL, "no resource bundle")
            .appendingPathComponent(name, isDirectory: true)
        return url
    }

    static let requiredFixtures = GoldenPresenceTests.requiredFixtures

    /// Every fixture on disk plus the required ones (a required fixture that vanished fails
    /// when it is read, never silently drops out of a parameterised test).
    static var fixtureNames: [String] {
        let dir = try? directory("Fixtures")
        let onDisk = ((try? FileManager.default.contentsOfDirectory(atPath: dir?.path ?? "")) ?? [])
            .filter { $0.hasSuffix(".fountain") }
            .map { String($0.dropLast(".fountain".count)) }
        return Set(onDisk).union(requiredFixtures).sorted()
    }

    static func fixtureBytes(_ name: String) throws -> [UInt8] {
        let url = try directory("Fixtures").appendingPathComponent("\(name).fountain")
        return Array(try Data(contentsOf: url))
    }

    static func fixtureText(_ name: String) throws -> String {
        decodeFountainText(try fixtureBytes(name))
    }

    static func golden(_ fixture: String, _ module: String) throws -> JValue {
        let url = try directory("Golden").appendingPathComponent("\(fixture).\(module).json")
        let data = try Data(contentsOf: url)  // a missing golden throws: the test fails
        return try JSONParser.parse(Array(data))
    }
}

// MARK: JSON value (exact strings)

/// Strings are compared by UTF-16 code units, objects by sorted keys: the Swift `String ==`
/// (canonical equivalence) must never decide a parity result.
indirect enum JValue: Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JValue])
    case object([(String, JValue)])
}

func utf16Less(_ a: String, _ b: String) -> Bool {
    a.utf16.lexicographicallyPrecedes(b.utf16)
}

func obj(_ pairs: [(String, JValue?)]) -> JValue {
    .object(pairs.compactMap { k, v in v.map { (k, $0) } }.sorted { utf16Less($0.0, $1.0) })
}

func num(_ n: Int) -> JValue { .number(Double(n)) }
func str(_ s: String?) -> JValue? { s.map { .string($0) } }

/// Serialisation equivalent to JSON.stringify for the value shapes the oracle emits.
func serialize(_ v: JValue) -> String {
    switch v {
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
    case .string(let s): return quote(s)
    case .array(let a): return "[" + a.map(serialize).joined(separator: ",") + "]"
    case .object(let o):
        return "{" + o.map { quote($0.0) + ":" + serialize($0.1) }.joined(separator: ",") + "}"
    }
}

private func quote(_ s: String) -> String {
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
                out += String(format: "\\u%04x", u.value)
            } else {
                out.unicodeScalars.append(u)
            }
        }
    }
    return out + "\""
}

/// Parsed JSON → first path where `expected` and `actual` differ, or nil.
func firstDifference(_ expected: JValue, _ actual: JValue, path: String = "$") -> String? {
    switch (expected, actual) {
    case (.null, .null): return nil
    case (.bool(let a), .bool(let b)): return a == b ? nil : "\(path): expected \(a), got \(b)"
    case (.number(let a), .number(let b)): return a == b ? nil : "\(path): expected \(a), got \(b)"
    case (.string(let a), .string(let b)):
        if a.utf16.elementsEqual(b.utf16) { return nil }
        return "\(path): expected \(quote(a).prefix(200)), got \(quote(b).prefix(200))"
    case (.array(let a), .array(let b)):
        for i in 0..<min(a.count, b.count) {
            if let d = firstDifference(a[i], b[i], path: "\(path)[\(i)]") { return d }
        }
        return a.count == b.count ? nil : "\(path): array length expected \(a.count), got \(b.count)"
    case (.object(let a), .object(let b)):
        let sa = a.sorted { utf16Less($0.0, $1.0) }
        let sb = b.sorted { utf16Less($0.0, $1.0) }
        let ka = sa.map(\.0)
        let kb = sb.map(\.0)
        if !ka.elementsEqual(kb, by: { $0.utf16.elementsEqual($1.utf16) }) {
            let missing = ka.filter { k in !kb.contains { $0.utf16.elementsEqual(k.utf16) } }
            let extra = kb.filter { k in !ka.contains { $0.utf16.elementsEqual(k.utf16) } }
            return "\(path): keys differ; missing in Swift: \(missing), extra in Swift: \(extra)"
        }
        for i in 0..<sa.count {
            if let d = firstDifference(sa[i].1, sb[i].1, path: "\(path).\(sa[i].0)") { return d }
        }
        return nil
    default:
        return "\(path): type mismatch: expected \(serialize(expected).prefix(120)), got \(serialize(actual).prefix(120))"
    }
}

// MARK: Minimal JSON parser

enum JSONParser {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func parse(_ bytes: [UInt8]) throws -> JValue {
        var p = Parser(bytes: bytes)
        p.skipSpace()
        let v = try p.value()
        p.skipSpace()
        guard p.i == bytes.count else { throw Failure(description: "trailing data at \(p.i)") }
        return v
    }

    struct Parser {
        let bytes: [UInt8]
        var i = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func skipSpace() {
            while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
        }

        mutating func value() throws -> JValue {
            guard i < bytes.count else { throw Failure(description: "unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var out: [(String, JValue)] = []
                skipSpace()
                if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(out) }
                while true {
                    skipSpace()
                    let k = try string()
                    skipSpace()
                    guard bytes[i] == UInt8(ascii: ":") else { throw Failure(description: "expected : at \(i)") }
                    i += 1
                    skipSpace()
                    out.append((k, try value()))
                    skipSpace()
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    guard bytes[i] == UInt8(ascii: "}") else { throw Failure(description: "expected } at \(i)") }
                    i += 1
                    return .object(out)
                }
            case UInt8(ascii: "["):
                i += 1
                var out: [JValue] = []
                skipSpace()
                if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(out) }
                while true {
                    skipSpace()
                    out.append(try value())
                    skipSpace()
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    guard bytes[i] == UInt8(ascii: "]") else { throw Failure(description: "expected ] at \(i)") }
                    i += 1
                    return .array(out)
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"):
                i += 4
                return .bool(true)
            case UInt8(ascii: "f"):
                i += 5
                return .bool(false)
            case UInt8(ascii: "n"):
                i += 4
                return .null
            default:
                let start = i
                while i < bytes.count, "+-0123456789.eE".utf8.contains(bytes[i]) { i += 1 }
                guard let d = Double(String(decoding: bytes[start..<i], as: UTF8.self)) else {
                    throw Failure(description: "bad number at \(start)")
                }
                return .number(d)
            }
        }

        mutating func string() throws -> String {
            guard bytes[i] == UInt8(ascii: "\"") else { throw Failure(description: "expected string at \(i)") }
            i += 1
            var units: [UInt16] = []
            var run = i
            func flush(_ upTo: Int) {
                if upTo > run { units.append(contentsOf: String(decoding: bytes[run..<upTo], as: UTF8.self).utf16) }
            }
            while i < bytes.count {
                let b = bytes[i]
                if b == UInt8(ascii: "\"") {
                    flush(i)
                    i += 1
                    return String(decoding: units, as: UTF16.self)
                }
                if b == UInt8(ascii: "\\") {
                    flush(i)
                    i += 1
                    switch bytes[i] {
                    case UInt8(ascii: "n"): units.append(0x0A)
                    case UInt8(ascii: "r"): units.append(0x0D)
                    case UInt8(ascii: "t"): units.append(0x09)
                    case UInt8(ascii: "b"): units.append(0x08)
                    case UInt8(ascii: "f"): units.append(0x0C)
                    case UInt8(ascii: "u"):
                        let hex = String(decoding: bytes[(i + 1)...(i + 4)], as: UTF8.self)
                        guard let v = UInt16(hex, radix: 16) else { throw Failure(description: "bad \\u at \(i)") }
                        units.append(v)
                        i += 4
                    default: units.append(UInt16(bytes[i]))  // \" \\ \/
                    }
                    i += 1
                    run = i
                    continue
                }
                i += 1
            }
            throw Failure(description: "unterminated string")
        }
    }
}

// MARK: Swift model -> golden JSON shape

func json(_ r: SourceRange) -> JValue { obj([("from", num(r.from)), ("to", num(r.to))]) }

func json(_ a: Annotation) -> JValue {
    obj([
        ("kind", .string(a.kind.rawValue)), ("text", .string(a.text)), ("range", json(a.range)),
        ("line", num(a.line)), ("unterminated", .bool(a.unterminated)),
    ])
}

func json(_ l: LexedLine) -> JValue {
    obj([
        ("kind", .string(l.kind.rawValue)), ("from", num(l.from)), ("to", num(l.to)),
        ("line", num(l.line)), ("raw", .string(l.raw)), ("text", .string(l.text)),
        ("forced", .bool(l.forced)), ("depth", l.depth.map(num)), ("sceneNumber", str(l.sceneNumber)),
        ("character", str(l.character)), ("extensions", str(l.extensions)),
        ("dual", l.dual.map { .bool($0) }), ("key", str(l.key)),
    ])
}

func json(_ s: InlineSpan) -> JValue {
    obj([
        ("text", .string(s.text)), ("bold", .bool(s.bold)), ("italic", .bool(s.italic)),
        ("underline", .bool(s.underline)), ("from", num(s.from)), ("to", num(s.to)),
    ])
}

func json(_ e: Element) -> JValue {
    obj([
        ("id", .string(e.id)), ("kind", .string(e.kind.rawValue)), ("range", json(e.range)),
        ("line", num(e.line)), ("lineCount", num(e.lineCount)), ("text", .string(e.text)),
        ("inline", .array(e.inline.map(json))), ("forced", .bool(e.forced)),
        ("character", str(e.character)), ("extensions", str(e.extensions)),
        ("dual", e.dual.map { .bool($0) }), ("speaker", str(e.speaker)),
        ("depth", e.depth.map(num)), ("sceneNumber", str(e.sceneNumber)),
    ])
}

func json(_ s: Scene) -> JValue {
    obj([
        ("id", .string(s.id)), ("number", .string(s.number)), ("declaredNumber", str(s.declaredNumber)),
        ("index", num(s.index)), ("heading", .string(s.heading)),
        ("intExt", s.intExt.map { .string($0.rawValue) } ?? .null), ("location", .string(s.location)),
        ("timeOfDay", s.timeOfDay.map { .string($0) } ?? .null), ("synopsis", str(s.synopsis)),
        ("sectionPath", .array(s.sectionPath.map { .string($0) })),
        ("elements", .array(s.elements.map(json))), ("range", json(s.range)), ("line", num(s.line)),
    ])
}

func json(_ n: SectionNode) -> JValue {
    obj([
        ("id", .string(n.id)), ("depth", num(n.depth)), ("title", .string(n.title)),
        ("synopsis", str(n.synopsis)), ("line", num(n.line)), ("range", json(n.range)),
        ("children", .array(n.children.map(json))),
        ("sceneIndexes", .array(n.sceneIndexes.map(num))),
    ])
}

func json(_ d: Diagnostic) -> JValue {
    obj([
        ("severity", .string(d.severity.rawValue)), ("code", .string(d.code.rawValue)),
        (
            "params",
            d.params.map { p in
                obj(
                    p.map { k, v in
                        switch v {
                        case .string(let s): return (k, JValue.string(s))
                        case .int(let i): return (k, num(i))
                        }
                    })
            }
        ),
        ("line", num(d.line)), ("range", json(d.range)),
    ])
}

func jsonMap<V>(_ m: OrderedMap<V>, _ f: (V) -> JValue) -> JValue {
    .object([("$map", .array(zip(m.keys, m.values).map { .array([.string($0), f($1)]) }))])
}

func jsonSet(_ items: [JValue]) -> JValue {
    .object([("$set", .array(items.sorted { serialize($0).utf16.lexicographicallyPrecedes(serialize($1).utf16) }))])
}

func json(_ s: Screenplay) -> JValue {
    obj([
        ("source", .string(s.source)),
        (
            "titlePage",
            obj([
                ("fields", jsonMap(s.titlePage.fields) { .array($0.map { .string($0) }) }),
                ("range", json(s.titlePage.range)), ("lineCount", num(s.titlePage.lineCount)),
            ])
        ),
        ("elements", .array(s.elements.map(json))),
        ("scenes", .array(s.scenes.map(json))),
        ("sections", .array(s.sections.map(json))),
        (
            "characters",
            jsonMap(s.characters) { c in
                obj([
                    ("name", .string(c.name)), ("speeches", num(c.speeches)), ("words", num(c.words)),
                    ("cueLines", .array(c.cueLines.map(num))),
                    ("sceneIndexes", .array(c.sceneIndexes.map(num))),
                ])
            }
        ),
        (
            "locations",
            jsonMap(s.locations) { l in
                obj([
                    ("name", .string(l.name)), ("count", num(l.count)), ("mixed", .bool(l.mixed)),
                    ("intExt", jsonSet(l.intExt.map { .string($0.rawValue) })),
                    ("lines", .array(l.lines.map(num))), ("sceneIndexes", .array(l.sceneIndexes.map(num))),
                ])
            }
        ),
        ("annotations", .array(s.annotations.map(json))),
        ("diagnostics", .array(s.diagnostics.map(json))),
    ])
}

/// The oracle's `lexer` module, from the public Swift API.
func lexerGolden(_ source: String) -> JValue {
    let mask = maskAnnotations(source)
    return obj([
        ("annotations", .array(mask.annotations.map(json))),
        ("lines", .array(lexDocument(masked: mask.masked).map(json))),
        ("maskedLength", num(mask.masked.utf16.count)),
    ])
}

/// The oracle's `inline` module.
func inlineGolden(_ source: String) -> JValue {
    let mask = maskAnnotations(source)
    var entries: [JValue] = []
    for line in lexDocument(masked: mask.masked) {
        for (origin, input) in [("text", line.text), ("raw", line.raw)] {
            if input.isEmpty || (origin == "raw" && exactlyEqual(input, line.text)) { continue }
            entries.append(
                obj([
                    ("line", num(line.line)), ("origin", .string(origin)), ("offset", num(line.from)),
                    ("input", .string(input)),
                    ("spans", .array(parseInline(input, offset: line.from).map(json))),
                    ("markers", .array(inlineMarkerRanges(input, offset: line.from).map(json))),
                    ("stripped", .string(stripEmphasis(input))),
                ]))
        }
    }
    return .array(entries)
}

// MARK: Exact string helpers for hand-written expectations

func u(_ s: String) -> [UInt16] { Array(s.utf16) }
func u(_ a: [String]) -> [[UInt16]] { a.map { Array($0.utf16) } }
func u(_ s: String?) -> [UInt16]? { s.map { Array($0.utf16) } }
