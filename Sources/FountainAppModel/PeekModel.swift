import FountainCore
import Foundation

/// A scene of a script as a card quotes it: where to go when it is clicked, and how it reads.
public struct SceneRef: Sendable, Equatable {
    /// The script's path below the project root (empty for a loose script).
    public var path: String
    public var script: String
    public var number: String
    /// The scene's title as the navigator shows it ("City Street"), and its time of day ("Dawn"), possibly empty.
    public var title: String
    public var time: String
    /// UTF-16 offset of the scene's heading in its script.
    public var offset: Int

    public init(path: String, script: String, number: String, title: String, time: String, offset: Int) {
        self.path = path
        self.script = script
        self.number = number
        self.title = title
        self.time = time
        self.offset = offset
    }

    /// "Static — Ep. 1 · Sc. 2".
    public var label: String { Loc.format("peek.sceneRef", script, number) }
    /// "city street, dawn", as the mockup's last-seen line reads.
    public var place: String { [title, time].filter { !$0.isEmpty }.joined(separator: ", ").lowercased() }
}

/// A real line quoted from a script, with where it comes from.
public struct SceneQuote: Sendable, Equatable {
    public var text: String
    public var scene: SceneRef
}

/// The card of a ⌘-click on a name (plan step 5, mockup state `peek`): computed synchronously from the index already in
/// memory. Pure and derived (I4): nothing here is stored.
public struct PeekCard: Sendable, Equatable {
    /// One script the sheet appears in: counts and the colour of the script's collection.
    public struct Script: Sendable, Equatable, Identifiable {
        public var path: String
        public var name: String
        public var colour: UInt32
        public var scenes: Int
        public var lines: Int
        public var id: String { path }
    }

    public var id: String
    public var kind: BibleEntryKind
    public var name: String
    /// The first line of the kind's first prose field (a character's role, a place's atmosphere), empty when it is empty.
    public var subtitle: String
    public var image: String?
    /// Per script, in the index's (membership) order; scripts where the sheet does not appear are left out.
    public var appearances: [Script]
    /// At most three. A character's dialogue; for a place the first action line of the scenes there (the heading when
    /// a scene has none). Scripts most recently modified first, then scene order.
    public var quotes: [SceneQuote]
    /// The last scene of the most recently modified script the sheet appears in.
    public var lastSeen: SceneRef?
    public var isPlace: Bool { kind == .location }
}

public enum PeekModel {
    public static let quoteCount = 3

    /// The card of sheet `id`, nil when the bible has no such sheet. `index` holds the project's scripts.
    public static func card(for id: String, bible: BibleFile, index: ProjectIndex) -> PeekCard? {
        guard let entry = bible.entries.first(where: { $0.id == id }) else { return nil }
        let colours = CollectionPalette.order(of: index.scripts.map(\.collection))
        let appearances: [PeekCard.Script] = BibleModel.appearances(of: entry, in: index).map { group in
            PeekCard.Script(
                path: group.path, name: group.name, colour: CollectionPalette.rgb(of: group.collection, in: colours),
                scenes: group.appearances.count, lines: group.appearances.reduce(0) { $0 + $1.lines })
        }
        let found = scenes(of: entry, in: index)
        return PeekCard(
            id: entry.id, kind: entry.kind, name: entry.name, subtitle: subtitle(of: entry), image: entry.image,
            appearances: appearances, quotes: quotes(of: entry, in: found), lastSeen: lastSeen(in: found))
    }

    /// The first line of the first prose field of the sheet's kind (role, atmosphere, significance, definition).
    public static func subtitle(of entry: BibleEntry) -> String {
        guard let field = entry.kind.fields.first, let text = entry.fields[field] else { return "" }
        return text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// Scenes the sheet appears in, scripts most recently modified first, then scene order within a script. A character
    /// appears where it speaks or has a cue, a place where the scene's location is one of its names (`BibleModel`'s rule);
    /// objects and notions have no counterpart in the parse.
    static func scenes(of entry: BibleEntry, in index: ProjectIndex) -> [(script: ProjectIndexScript, scene: OutlineScene)] {
        var out: [(script: ProjectIndexScript, scene: OutlineScene)] = []
        let names = BibleModel.covered(entry)
        for script in index.scriptsByRecency {
            for scene in script.analysis.scenes {
                switch entry.kind {
                case .character where scene.characters.contains(where: { names.contains(BibleModel.key($0.name)) }):
                    out.append((script, scene))
                case .location where names.contains(BibleModel.key(scene.title)):
                    out.append((script, scene))
                default: break
                }
            }
        }
        return out
    }

    public static func ref(_ script: ProjectIndexScript, _ scene: OutlineScene) -> SceneRef {
        SceneRef(
            path: script.path, script: script.name, number: scene.number, title: scene.title, time: scene.timeLabel,
            offset: scene.offset)
    }

    /// The real lines of `found` (at most `limit`), in its order: a character's dialogue, a place's first action line
    /// (the heading when the scene has none).
    static func quotes(
        of entry: BibleEntry, in found: [(script: ProjectIndexScript, scene: OutlineScene)], limit: Int = quoteCount
    ) -> [SceneQuote] {
        var out: [SceneQuote] = []
        let names = BibleModel.covered(entry)
        for (script, scene) in found {
            switch entry.kind {
            case .character:
                for character in scene.characters where names.contains(BibleModel.key(character.name)) {
                    for text in character.samples {
                        out.append(SceneQuote(text: text, scene: ref(script, scene)))
                        if out.count == limit { return out }
                    }
                }
            case .location:
                out.append(SceneQuote(text: scene.action.isEmpty ? scene.heading : scene.action, scene: ref(script, scene)))
                if out.count == limit { return out }
            case .object, .concept:
                return out
            }
        }
        return out
    }

    /// The last scene, in the first script of `found` (the most recently modified one that has the sheet), where it
    /// appears.
    static func lastSeen(in found: [(script: ProjectIndexScript, scene: OutlineScene)]) -> SceneRef? {
        guard let top = found.first else { return nil }
        return found.last { $0.script.path == top.script.path }.map { ref($0.script, $0.scene) }
    }
}
