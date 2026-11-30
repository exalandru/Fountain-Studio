import Foundation

/// Resource bundle holding the UI string catalog, and the lookup every view uses.
public enum FountainAppModelInfo {
    public static var resourceBundle: Bundle { Bundle.module }
}

/// UI strings. Keys live in `Resources/Localizable.xcstrings` (EN + FR, I9).
public enum Loc {
    public static func string(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: FountainAppModelInfo.resourceBundle)
    }

    /// Singular key (`<key>.one`) for exactly one, the plural key otherwise; the count is the format argument.
    public static func count(_ key: String, _ n: Int) -> String {
        String(format: string(n == 1 ? key + ".one" : key), locale: Locale.current, n)
    }

    public static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: string(key), locale: Locale.current, arguments: args)
    }
}
