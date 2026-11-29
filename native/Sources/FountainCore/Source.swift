import Foundation

/// Decodes file bytes the way the TS oracle does (`readFileSync(path, 'utf8')`): UTF-8, invalid
/// sequences become U+FFFD, and a byte order mark is NOT stripped: it reaches the domain as
/// U+FEFF. (Foundation's `String(data:encoding:)` and `String(contentsOf:)` may drop the BOM;
/// do not use them for script text.)
public func decodeFountainText(_ bytes: some Collection<UInt8>) -> String {
    String(decoding: bytes, as: UTF8.self)
}

extension LexDocument {
    /// The document as UTF-8 bytes, exactly the bytes `decodeFountainText` was given when the
    /// text had no invalid sequences: the text model never normalises, re-encodes line endings,
    /// or strips a BOM (invariant I2).
    public func encodedBytes() -> [UInt8] {
        Array(text.utf8)
    }
}
