import Foundation

// Text primitives (src/shared/text/index.ts): comparison that ignores accents.
// Folding is for searching, never for identity.

/// Uppercase, accents removed: NFD, drop `\p{Diacritic}`, full upper-case mapping.
public func foldDiacritics(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars
    where !scalar.properties.isDiacritic {
        out.append(contentsOf: scalar.properties.uppercaseMapping.unicodeScalars)
    }
    return String(out)
}

/// Whether `needle` occurs in `haystack`, ignoring case and diacritics.
public func foldedIncludes(_ haystack: String, _ needle: String) -> Bool {
    if needle.isEmpty { return true }
    return indexOf(units(foldDiacritics(haystack)), units(foldDiacritics(needle))) != -1
}

/// Whether the two strings are the same name, ignoring case and diacritics.
public func foldedEquals(_ a: String, _ b: String) -> Bool {
    exactlyEqual(foldDiacritics(a), foldDiacritics(b))
}
