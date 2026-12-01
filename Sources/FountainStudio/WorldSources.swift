import FountainAI
import FountainAppModel
import FountainCore
import Foundation

/// Where a world event's source (script path + scene heading + quote, plan D-F: never offsets) points NOW (plan I-P7).
enum SourceResolution: Equatable {
    /// `offset`: the quote's start in the script's text (the scene's start when the source has no quote);
    /// `scene`: the scene's number in the current text.
    case found(path: String, offset: Int, scene: String)
    /// The script, the scene or the quote is not in the current text. The source stays in the file; it is shown dimmed.
    case notFound
}

enum WorldSources {
    /// The script of `reference`: its path when it is still a member, else the one member with the same file name
    /// (exactly one, else none: a moved script is found again, a guess is never made).
    static func script(of reference: SourceRef, in index: ProjectIndex) -> ProjectIndexScript? {
        if let exact = index.script(at: reference.script) { return exact }
        let file = reference.script.split(separator: "/").last.map(String.init) ?? reference.script
        let same = index.scripts.filter { ($0.path.split(separator: "/").last.map(String.init) ?? $0.path) == file }
        return same.count == 1 ? same[0] : nil
    }

    /// Resolves one source against the CURRENT text of its script. `text` gives a script's text by its path (the live text of
    /// an open document, the file otherwise), nil when it cannot be had. The scene is found by its heading (case and accents
    /// folded), then the quote is searched inside it with the finding locator (exact, then folded, then its leading words);
    /// a quote that is not found makes the source unresolved. No offset of the file is ever stored or trusted.
    static func resolve(_ reference: SourceRef, in index: ProjectIndex, text: (String) -> String?) -> SourceResolution {
        guard let script = script(of: reference, in: index), let body = text(script.path),
            let scene = script.analysis.scenes.first(where: { foldedEquals($0.heading, reference.scene) })
        else { return .notFound }
        let quote = reference.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = body as NSString
        let span = SceneSpan(number: scene.number, heading: scene.heading, range: NSRange(location: scene.offset, length: max(0, min(scene.end, ns.length) - scene.offset)))
        guard span.range.location <= ns.length else { return .notFound }
        if quote.isEmpty { return .found(path: script.path, offset: scene.offset, scene: scene.number) }
        guard let located = locate(reference: FindingReference(sceneNumber: scene.number, heading: scene.heading, quote: quote), scenes: [span], text: ns),
            located.quoteFound
        else { return .notFound }
        return .found(path: script.path, offset: located.range.location, scene: scene.number)
    }

    /// The text of each script in `paths`, read off the main thread (a script that cannot be read is absent).
    static func load(_ paths: Set<String>, root: URL) async -> [String: String] {
        await Task.detached(priority: .userInitiated) {
            var out: [String: String] = [:]
            for path in paths {
                if let data = try? Data(contentsOf: root.appendingPathComponent(path)) { out[path] = decodeFountainText(data) }
            }
            return out
        }.value
    }
}
