import AppKit
import Foundation
import FountainCore
import FountainEditor
import Testing

/// Fixtures are read straight from `Tests/Fixtures` (located from this file), fonts from the
/// app target's resource folder, so the editor tests need no resource bundle of their own.
enum EditorFixtures {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let fonts: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/FountainStudio/Resources/Fonts")

    nonisolated(unsafe) static var fontsRegistered = false

    @MainActor static func registerFonts() {
        if !fontsRegistered {
            EditorFonts.register(directory: fonts)
            fontsRegistered = true
        }
    }

    static var names: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return files.filter { $0.hasSuffix(".fountain") }.map { String($0.dropLast(".fountain".count)) }.sorted()
    }

    static func bytes(_ name: String) throws -> [UInt8] {
        Array(try Data(contentsOf: root.appendingPathComponent("\(name).fountain")))
    }

    static func text(_ name: String) throws -> String { decodeFountainText(try bytes(name)) }
}
