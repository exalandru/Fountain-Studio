import Foundation
import Testing
@testable import FountainAppModel

/// I9: every UI string exists in EN and FR. Reads the compiled tables from the built bundle,
/// i.e. exactly what the app loads at runtime.
@Suite struct LocalizationTests {
    static func table(_ language: String) throws -> [String: String] {
        let bundle = FountainAppModelInfo.resourceBundle
        let path = try #require(
            bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language),
            "no compiled Localizable.strings for \(language)")
        let table = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
        return table
    }

    @Test func englishAndFrenchKeySetsAreIdentical() throws {
        let en = try Self.table("en")
        let fr = try Self.table("fr")
        #expect(!en.isEmpty)
        #expect(Set(en.keys).subtracting(fr.keys).sorted() == [], "keys missing in fr")
        #expect(Set(fr.keys).subtracting(en.keys).sorted() == [], "keys missing in en")
    }

    @Test func noValueIsEmpty() throws {
        for language in ["en", "fr"] {
            for (key, value) in try Self.table(language) {
                #expect(!value.trimmingCharacters(in: .whitespaces).isEmpty, "\(language): empty value for \(key)")
            }
        }
    }

    @Test func frenchDiffersFromEnglishWhereExpected() throws {
        #expect(try Self.table("fr")["welcome.open"] == "Ouvrir…")
    }

    /// A French string uses the same format specifiers as its English source (a swapped or missing %@ crashes or garbles).
    @Test func frenchKeepsTheFormatSpecifiers() throws {
        let en = try Self.table("en"), fr = try Self.table("fr")
        func specifiers(_ s: String) -> [String] {
            let regex = try! NSRegularExpression(pattern: "%(?:\\d+\\$)?l?[d@]")
            return regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]).replacingOccurrences(of: "l", with: "") }
        }
        for (key, value) in en {
            #expect(specifiers(value).sorted() == specifiers(fr[key] ?? "").sorted(), "format specifiers differ for \(key)")
        }
    }

    /// French typography: a no-break space before : ; ! ? and » and after «; never a plain space there.
    @Test func frenchTypography() throws {
        let fr = try Self.table("fr")
        let plain = try NSRegularExpression(pattern: "[ ][:;!?»]|«[ ]")
        let bare = try NSRegularExpression(pattern: "[^\\s\u{00a0}\u{202f}«][;!?»]|[^\\s\u{00a0}\u{202f}]:(?=\\s)|«[^\u{00a0}\u{202f}]")
        for (key, value) in fr {
            let range = NSRange(value.startIndex..., in: value)
            #expect(plain.firstMatch(in: value, range: range) == nil, "plain space before French punctuation in \(key): \(value)")
            #expect(bare.firstMatch(in: value, range: range) == nil, "French punctuation without a no-break space in \(key): \(value)")
            #expect(!value.contains("'"), "straight apostrophe in \(key)")
            #expect(!value.contains("..."), "three dots instead of … in \(key)")
        }
    }

    /// Every key of the Settings window exists in both languages.
    @Test func settingsKeysExist() throws {
        let en = try Self.table("en"), fr = try Self.table("fr")
        for key in ["settings.title", "settings.general", "settings.editor", "settings.assistant", "settings.language.relaunch", "menu.app.settings"] {
            #expect(en[key] != nil && fr[key] != nil, "missing \(key)")
        }
        #expect(fr["settings.language.relaunch"] != en["settings.language.relaunch"])
    }

    /// Every key the code asks for by literal name exists (a typo would show the raw key in the UI).
    @Test func everyKeyUsedInTheSourcesExists() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let en = try Self.table("en")
        let regex = try NSRegularExpression(pattern: #"Loc\.\w+\(\s*"([A-Za-z0-9_.]+)""#)
        var scanned = 0
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            scanned += 1
            for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let key = String(text[Range(m.range(at: 1), in: text)!])
                if key.hasSuffix(".") { continue }  // a prefix of a computed key
                #expect(en[key] != nil, "\(url.lastPathComponent): unknown key \(key)")
            }
        }
        #expect(scanned > 50)
    }
}
