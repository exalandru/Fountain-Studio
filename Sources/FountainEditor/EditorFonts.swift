import AppKit
import CoreText

/// Courier Prime (bundled by the app target, OFL). The library only resolves it by name and
/// falls back to Courier when it is not registered, so tests and tools can run without the app
/// bundle; `register(directory:)` registers the faces of a directory for the process.
public enum EditorFonts {
    public static let family = "Courier Prime"

    @discardableResult
    public static func register(directory: URL) -> Int {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "ttf" }
        var count = 0
        for url in files {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { count += 1 }
        }
        return count
    }

    public static var isCourierPrimeAvailable: Bool {
        NSFont(name: "CourierPrime-Regular", size: 12) != nil
    }

    static func font(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let name: String
        switch (bold, italic) {
        case (false, false): name = "CourierPrime-Regular"
        case (true, false): name = "CourierPrime-Bold"
        case (false, true): name = "CourierPrime-Italic"
        case (true, true): name = "CourierPrime-BoldItalic"
        }
        if let f = NSFont(name: name, size: size) { return f }
        let fallback = NSFont(name: "Courier", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if traits.isEmpty { return fallback }
        let d = fallback.fontDescriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: d, size: size) ?? fallback
    }
}
