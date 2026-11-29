import CoreText
import Foundation
import os

/// Registers the bundled Courier Prime faces for this process (no system install).
enum FontRegistry {
    private static let log = Logger(subsystem: "com.exalandru.fountainstudio", category: "fonts")

    /// Returns the PostScript-less file names that registered successfully.
    @discardableResult
    static func registerBundledFonts() -> [String] {
        guard let dir = Bundle.module.url(forResource: "Fonts", withExtension: nil) else {
            report("fonts: Fonts resource directory not found")
            return []
        }
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "ttf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var ok: [String] = []
        for url in files {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                ok.append(url.lastPathComponent)
            } else {
                report("fonts: FAILED \(url.lastPathComponent): \(error?.takeRetainedValue().localizedDescription ?? "unknown")")
            }
        }
        report("fonts: registered \(ok.count)/\(files.count) (\(ok.joined(separator: ", ")))")
        return ok
    }

    private static func report(_ message: String) {
        log.notice("\(message, privacy: .public)")
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
