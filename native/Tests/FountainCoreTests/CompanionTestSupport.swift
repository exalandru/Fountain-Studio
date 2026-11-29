import Foundation
import Testing

import FountainCore

// Helpers shared by the Step 2b suites (companion format, Electron import, assistant).

// MARK: JValue access

extension JValue {
    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var arrayValue: [JValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var numberValue: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    var intValue: Int? { numberValue.map { Int($0) } }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }
}

/// `JSONValue` (Core) as the test-side `JValue`, keys sorted, non-finite numbers as null (what
/// `JSON.stringify` makes of them).
func jvalue(_ value: JSONValue) -> JValue {
    switch value {
    case .null: return .null
    case .bool(let b): return .bool(b)
    case .number(let d): return d.isFinite ? .number(d) : .null
    case .string(let s): return .string(s)
    case .array(let a): return .array(a.map(jvalue))
    case .object(let o):
        return .object(
            o.entries.map { ($0.key, jvalue($0.value)) }.sorted { utf16Less($0.0, $1.0) })
    }
}

func optNum(_ d: Double?) -> JValue { d.flatMap { $0.isFinite ? JValue.number($0) : nil } ?? .null }
func optStr(_ s: String?) -> JValue { s.map { .string($0) } ?? .null }

// MARK: Bundle resources

enum CompanionResources {
    static func directory(_ components: String...) throws -> URL {
        var url = try Resources.directory("Fixtures")
        for component in components { url.appendPathComponent(component, isDirectory: true) }
        return url
    }

    /// File names (without extension) of `Fixtures/<components>` having the extension.
    static func names(_ ext: String, in components: String...) -> [String] {
        var url = try? Resources.directory("Fixtures")
        for component in components { url?.appendPathComponent(component, isDirectory: true) }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: url?.path ?? "")) ?? []
        return files.filter { $0.hasSuffix(".\(ext)") }.map { String($0.dropLast(ext.count + 1)) }.sorted()
    }

    /// The text of a fixture file, decoded like the oracle reads it (UTF-8, BOM kept as U+FEFF).
    static func text(_ components: String..., file: String) throws -> String {
        var url = try Resources.directory("Fixtures")
        for component in components { url.appendPathComponent(component, isDirectory: true) }
        url.appendPathComponent(file)
        return decodeFountainText(Array(try Data(contentsOf: url)))
    }

    static func golden(_ name: String) throws -> JValue {
        let url = try Resources.directory("Golden").appendingPathComponent("\(name).json")
        return try JSONParser.parse(Array(try Data(contentsOf: url)))
    }
}

/// Records a parity difference with its name.
func expectNoDifference(_ expected: JValue, _ actual: JValue, _ name: String) {
    if let difference = firstDifference(expected, actual) {
        Issue.record("\(name): first difference at \(difference)")
    }
}
