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
}
