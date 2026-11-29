import Foundation

/// Result of neutralising boneyard and notes (src/shared/fountain/mask.ts).
///
/// Every masked UTF-16 unit becomes a space, line breaks are preserved: `masked` has the same
/// UTF-16 length as the source and every offset computed on it is valid in the source.
public struct MaskResult: Sendable {
    public let masked: String
    public let annotations: [Annotation]
}

public func maskAnnotations(_ source: String) -> MaskResult {
    let src = units(source)
    let (masked, annotations) = maskUnits(src)
    return MaskResult(masked: decode(masked), annotations: annotations)
}

func maskUnits(_ src: Units) -> (masked: Units, annotations: [Annotation]) {
    let scan = scanAnnotations(src, from: 0, startLine: 0, convergeFrom: Int.max) { _ in false }
    var masked = src
    for a in scan.annotations { blank(&masked, a.range.from, a.range.to) }
    return (masked, scan.annotations)
}

/// Replaces a range with spaces, preserving line breaks.
func blank(_ chars: inout Units, _ from: Int, _ to: Int) {
    var i = from
    while i < to {
        if chars[i] != 0x0A && chars[i] != 0x0D { chars[i] = 0x20 }
        i += 1
    }
}

/// The delimiter scanner. Starting at `from` (a position where the scanner is outside any
/// annotation) it walks the text like the TS `maskAnnotations`. `startLine` is the number of
/// `\n` before `from`. From `convergeFrom` on, `converge(i)` is asked at every position the
/// scanner visits outside an annotation; when it answers true the scan stops at `i`
/// (incremental re-mask: the rest of the text is known to scan like the previous version).
func scanAnnotations(
    _ src: Units, from: Int, startLine: Int, convergeFrom: Int, converge: (Int) -> Bool
) -> (annotations: [Annotation], stoppedAt: Int) {
    let n = src.count
    var annotations: [Annotation] = []
    var i = from
    var line = startLine
    var linePos = from  // newlines in src[from..<linePos] are counted in `line`

    while true {
        if i >= convergeFrom, converge(i) { return (annotations, i) }
        if i >= n { return (annotations, i) }

        let c = src[i]
        var kind: AnnotationKind?
        if i + 1 < n {
            let d = src[i + 1]
            if c == 0x2F, d == 0x2A {  // "/*"
                kind = .boneyard
            } else if c == 0x5B, d == 0x5B {  // "[["
                kind = .note
            }
        }
        guard let kind else {
            i += 1
            continue
        }

        let contentStart = i + 2
        let closeAt = indexOf(src, kind == .boneyard ? [0x2A, 0x2F] : [0x5D, 0x5D], from: contentStart)
        let unterminated = closeAt == -1
        let end = unterminated ? n : closeAt + 2

        while linePos < i {
            if src[linePos] == 0x0A { line += 1 }
            linePos += 1
        }
        annotations.append(
            Annotation(
                kind: kind,
                text: decode(src[min(contentStart, n)..<(unterminated ? n : closeAt)]),
                range: SourceRange(from: i, to: end),
                line: line,
                unterminated: unterminated
            ))
        i = end
    }
}
