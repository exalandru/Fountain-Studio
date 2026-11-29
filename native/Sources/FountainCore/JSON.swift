import Foundation

// A JSON value that behaves like what `JSON.parse` returns: object keys keep their insertion
// order, a duplicated key keeps its first position and its last value, strings are compared by
// code units. The companion-folder codecs read and write through it so unknown fields survive
// a round trip (FORMAT.md).

/// A parsed JSON document.
public indirect enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object(OrderedMap<JSONValue>)

    public struct ParseError: Error, Equatable, Sendable, CustomStringConvertible {
        public var offset: Int
        public var description: String { "invalid JSON at byte \(offset)" }
    }

    /// `JSON.parse`: strict RFC 8259 grammar, nothing else accepted (no BOM, no comments, no
    /// trailing commas, no leading zeros). A number beyond the Double range reads as infinity,
    /// like in JavaScript.
    public static func parse(_ text: String) throws -> JSONValue {
        var reader = JSONReader(bytes: Array(text.utf8))
        reader.skipSpace()
        let value = try reader.value(depth: 0)
        reader.skipSpace()
        guard reader.i == reader.bytes.count else { throw ParseError(offset: reader.i) }
        return value
    }

    // MARK: Typed access (nil when the value has another type)

    public var objectValue: OrderedMap<JSONValue>? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    // MARK: Serialisation

    /// Deterministic text: object keys sorted by UTF-16 code units, two-space indentation, a
    /// trailing newline. A non-finite number is written as `null`, like `JSON.stringify`.
    public func encoded() -> String { toOut().stringified(indent: 2) + "\n" }

    func toOut() -> JSONOut {
        switch self {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .number(let d): return .number(d)
        case .string(let s): return .string(s)
        case .array(let a): return .array(a.map { $0.toOut() })
        case .object(let o):
            let sorted = o.entries.sorted { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }
            return .object(sorted.map { ($0.key, $0.value.toOut()) })
        }
    }
}

extension OrderedMap: Equatable where Value: Equatable {
    /// Same keys (by code units) and equal values; the order of insertion is not part of the
    /// value (the encoder sorts keys, so a decoded file and its re-encoding must compare equal).
    public static func == (lhs: OrderedMap<Value>, rhs: OrderedMap<Value>) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (key, value) in lhs.entries {
            guard let other = rhs[key], other == value else { return false }
        }
        return true
    }
}

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let d = try? container.decode(Double.self) {
            self = .number(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else {
            let o = try container.decode([String: JSONValue].self)
            var map = OrderedMap<JSONValue>()
            for key in o.keys.sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) }) {
                map[key] = o[key]
            }
            self = .object(map)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o):
            var dictionary: [String: JSONValue] = [:]
            for (key, value) in o.entries { dictionary[key] = value }
            try container.encode(dictionary)
        }
    }
}

// MARK: Reader

private struct JSONReader {
    let bytes: [UInt8]
    var i = 0
    static let maxDepth = 128

    init(bytes: [UInt8]) { self.bytes = bytes }

    typealias Failure = JSONValue.ParseError

    mutating func skipSpace() {
        while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 {
            i += 1
        }
    }

    mutating func value(depth: Int) throws -> JSONValue {
        guard depth < Self.maxDepth, i < bytes.count else { throw Failure(offset: i) }
        switch bytes[i] {
        case UInt8(ascii: "{"):
            i += 1
            var map = OrderedMap<JSONValue>()
            skipSpace()
            if i < bytes.count, bytes[i] == UInt8(ascii: "}") {
                i += 1
                return .object(map)
            }
            while true {
                skipSpace()
                let key = try string()
                skipSpace()
                guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw Failure(offset: i) }
                i += 1
                skipSpace()
                map[key] = try value(depth: depth + 1)
                skipSpace()
                guard i < bytes.count else { throw Failure(offset: i) }
                if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                guard bytes[i] == UInt8(ascii: "}") else { throw Failure(offset: i) }
                i += 1
                return .object(map)
            }
        case UInt8(ascii: "["):
            i += 1
            var items: [JSONValue] = []
            skipSpace()
            if i < bytes.count, bytes[i] == UInt8(ascii: "]") {
                i += 1
                return .array(items)
            }
            while true {
                skipSpace()
                items.append(try value(depth: depth + 1))
                skipSpace()
                guard i < bytes.count else { throw Failure(offset: i) }
                if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                guard bytes[i] == UInt8(ascii: "]") else { throw Failure(offset: i) }
                i += 1
                return .array(items)
            }
        case UInt8(ascii: "\""):
            return .string(try string())
        case UInt8(ascii: "t"):
            try literal("true")
            return .bool(true)
        case UInt8(ascii: "f"):
            try literal("false")
            return .bool(false)
        case UInt8(ascii: "n"):
            try literal("null")
            return .null
        default:
            return .number(try number())
        }
    }

    mutating func literal(_ word: String) throws {
        let w = Array(word.utf8)
        guard i + w.count <= bytes.count, Array(bytes[i..<(i + w.count)]) == w else { throw Failure(offset: i) }
        i += w.count
    }

    mutating func number() throws -> Double {
        let start = i
        func digit(_ k: Int) -> Bool { k < bytes.count && bytes[k] >= 0x30 && bytes[k] <= 0x39 }
        if i < bytes.count, bytes[i] == UInt8(ascii: "-") { i += 1 }
        guard digit(i) else { throw Failure(offset: start) }
        if bytes[i] == 0x30 {
            i += 1
        } else {
            while digit(i) { i += 1 }
        }
        if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
            i += 1
            guard digit(i) else { throw Failure(offset: i) }
            while digit(i) { i += 1 }
        }
        if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
            i += 1
            if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
            guard digit(i) else { throw Failure(offset: i) }
            while digit(i) { i += 1 }
        }
        guard let d = Double(String(decoding: bytes[start..<i], as: UTF8.self)) else {
            throw Failure(offset: start)
        }
        return d
    }

    mutating func string() throws -> String {
        guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw Failure(offset: i) }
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
            if b < 0x20 { throw Failure(offset: i) }
            if b == UInt8(ascii: "\\") {
                flush(i)
                i += 1
                guard i < bytes.count else { throw Failure(offset: i) }
                switch bytes[i] {
                case UInt8(ascii: "n"): units.append(0x0A)
                case UInt8(ascii: "r"): units.append(0x0D)
                case UInt8(ascii: "t"): units.append(0x09)
                case UInt8(ascii: "b"): units.append(0x08)
                case UInt8(ascii: "f"): units.append(0x0C)
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): units.append(UInt16(bytes[i]))
                case UInt8(ascii: "u"):
                    guard i + 4 < bytes.count else { throw Failure(offset: i) }
                    var v: UInt16 = 0
                    for k in 1...4 {
                        let c = bytes[i + k]
                        let d: UInt16
                        switch c {
                        case 0x30...0x39: d = UInt16(c - 0x30)
                        case 0x41...0x46: d = UInt16(c - 0x41 + 10)
                        case 0x61...0x66: d = UInt16(c - 0x61 + 10)
                        default: throw Failure(offset: i + k)
                        }
                        v = v << 4 | d
                    }
                    units.append(v)
                    i += 4
                default: throw Failure(offset: i)
                }
                i += 1
                run = i
                continue
            }
            i += 1
        }
        throw Failure(offset: i)
    }
}
