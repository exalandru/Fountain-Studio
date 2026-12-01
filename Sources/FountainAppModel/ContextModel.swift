import FountainCore
import Foundation
import Observation

/// What the project knows about the scene of the caret (plan step 5, P7, mockup state `context`): the characters present,
/// the place, the canon and the ideas about them. Pure and derived (I4), no AI; built from the project index already in
/// memory, the project's bible, canon and ideas. A section the project has nothing for is empty, and the tab draws no
/// heading for an empty section.
public struct ContextModel: Sendable, Equatable {
    /// A relation of one present character to another present one, from the bible (`BibleRelation`).
    public struct Relation: Sendable, Equatable {
        public var other: String
        public var text: String
    }

    /// A character present in the scene.
    public struct Person: Sendable, Equatable, Identifiable {
        /// The sheet's name, or the cue's name when the character has no sheet.
        public var name: String
        public var sheetID: String?
        /// The first line of the sheet's role (empty without a sheet or a role).
        public var role: String
        /// The relations this character's sheet holds towards the others present (each relation once, on its source).
        public var relations: [Relation]
        /// The last scene of the most recently modified OTHER script the character appears in.
        public var lastElsewhere: SceneRef?
        /// One real line of the character: from `lastElsewhere` when it has one there, else from anywhere but this scene.
        public var line: SceneQuote?
        public var id: String { name }
    }

    /// Another script the place appears in, with the numbers of its scenes there.
    public struct PlaceScript: Sendable, Equatable, Identifiable {
        public var path: String
        public var name: String
        public var numbers: [String]
        /// The heading of the first of those scenes (a click opens the script there).
        public var offset: Int
        public var id: String { path }
    }

    /// The scene's location sheet.
    public struct Place: Sendable, Equatable {
        public var sheetID: String
        public var name: String
        /// The first line of the sheet's atmosphere.
        public var atmosphere: String
        /// The OTHER scripts where the place appears, in the index's order.
        public var elsewhere: [PlaceScript]
    }

    /// The source of a canon fact, as `canon.json` holds it, and the scene it names when the script has a scene with that
    /// heading (case and accents folded); nil = the source is not found in the current text.
    public struct Source: Sendable, Equatable {
        public var ref: SourceRef
        public var script: String
        public var scene: SceneRef?
    }

    /// An accepted fact of the canon about a sheet present here.
    public struct Fact: Sendable, Equatable, Identifiable {
        public var id: String
        public var text: String
        public var sources: [Source]
    }

    /// An idea card tagged with a sheet present here.
    public struct Idea: Sendable, Equatable, Identifiable {
        public var id: String
        public var kind: IdeaKind
        public var text: String
        /// The names of its sheets that are present here, in the card's order.
        public var names: [String]
    }

    public var scene: OutlineScene
    public var people: [Person]
    public var place: Place?
    public var canon: [Fact]
    public var ideas: [Idea]

    /// The model of `scene` (a scene of the script at `scriptPath` in `index`; `index` holds the live analysis of that
    /// script).
    public static func build(
        scene: OutlineScene, scriptPath: String?, index: ProjectIndex, bible: BibleFile, canon: CanonFile = CanonFile(),
        ideas: IdeasFile = IdeasFile()
    ) -> ContextModel {
        // Characters, in the order of the scene (first cue first); two cues one sheet covers are one person.
        var people: [Person] = []
        var entries: [BibleEntry] = []
        var seen = Set<String>()
        for character in scene.characters {
            let key = BibleModel.key(character.name)
            let sheet = bible.entries.first { $0.kind == .character && BibleModel.covered($0).contains(key) }
            guard seen.insert(sheet?.id ?? "cue:" + key).inserted else { continue }
            // A character without a sheet is looked up by its cue's name (the same rule as a sheet with that one name).
            let entry = sheet ?? BibleEntry(id: "", kind: .character, name: character.name)
            let found = PeekModel.scenes(of: entry, in: index)
            let elsewhere = found.filter { $0.script.path != scriptPath }
            let others = found.filter { !($0.script.path == scriptPath && $0.scene.offset == scene.offset) }
            // The line comes from the last appearance shown above it (the mockup's pairing); else from anywhere but here.
            let last = PeekModel.lastSeen(in: elsewhere)
            let lastScene = elsewhere.filter { last != nil && $0.script.path == last?.path && $0.scene.offset == last?.offset }
            let line = PeekModel.quotes(of: entry, in: lastScene, limit: 1).first ?? PeekModel.quotes(of: entry, in: others, limit: 1).first
            people.append(Person(
                name: entry.name, sheetID: sheet?.id, role: sheet.map(PeekModel.subtitle(of:)) ?? "", relations: [],
                lastElsewhere: last, line: line))
            entries.append(entry)
        }
        // Relations among those present: each relation of the bible once, on the card of the sheet that holds it, in the
        // order of presence of its target. Both directions show (A -> B on A, B -> A on B).
        for (i, entry) in entries.enumerated() where people[i].sheetID != nil {
            for (j, other) in entries.enumerated() where j != i && people[j].sheetID != nil {
                guard let relation = entry.relations.first(where: { $0.target == other.id }) else { continue }
                let text = relation.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { people[i].relations.append(Relation(other: other.name, text: text)) }
            }
        }

        // The place: the location sheet of the scene's location (the Bible's location key).
        var place: Place?
        let locationKey = BibleModel.key(scene.title)
        if let sheet = bible.entries.first(where: { $0.kind == .location && BibleModel.covered($0).contains(locationKey) }) {
            var elsewhere: [PlaceScript] = []
            for script in index.scripts where script.path != scriptPath {
                let there = script.analysis.scenes.filter { BibleModel.covered(sheet).contains(BibleModel.key($0.title)) }
                guard let first = there.first else { continue }
                elsewhere.append(PlaceScript(path: script.path, name: script.name, numbers: there.map(\.number), offset: first.offset))
            }
            let atmosphere = sheet.fields["atmosphere"].flatMap { $0.split(whereSeparator: \.isNewline).first }
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            place = Place(sheetID: sheet.id, name: sheet.name, atmosphere: atmosphere, elsewhere: elsewhere)
        }

        // Canon and ideas about these sheets.
        let ids = Set(people.compactMap(\.sheetID) + [place?.sheetID].compactMap { $0 })
        let facts = canon.facts.filter { ids.contains($0.sheet) }.map { fact in
            Fact(id: fact.id, text: fact.text, sources: fact.sources.map { source(of: $0, in: index) })
        }
        var names: [String: String] = [:]
        for entry in bible.entries where ids.contains(entry.id) { names[entry.id] = entry.name }
        let related = ideas.cards.filter { !ids.isDisjoint(with: $0.sheets) }.map { card in
            Idea(id: card.id, kind: card.kind, text: card.text, names: card.sheets.compactMap { names[$0] })
        }
        return ContextModel(scene: scene, people: people, place: place, canon: facts, ideas: related)
    }

    /// A canon source as the tab shows it: the script's name and, when the script holds a scene with that heading, the scene.
    static func source(of ref: SourceRef, in index: ProjectIndex) -> Source {
        let script = index.script(at: ref.script)
        let scene = script?.analysis.scenes.first { foldedEquals($0.heading, ref.scene) }
        return Source(
            ref: ref, script: script?.name ?? ProjectIndex.displayName(of: ref.script),
            scene: script.flatMap { s in scene.map { PeekModel.ref(s, $0) } })
    }
}

/// The Context tab's model, following the caret: rebuilt when the scene of the caret changes, when a new analysis is
/// applied (at most every analysis delay, 250 ms after typing stops: the navigator's debounce) or when the project's
/// mirrors change; a caret move inside the scene and a keystroke cost one scene lookup (binary search) and nothing else.
@MainActor
@Observable
public final class ContextFollower {
    public struct Key: Equatable, Sendable {
        public var scene: String?
        public var analysis: Int
        public var project: Int
        public var member: Bool
    }

    public private(set) var model: ContextModel?
    /// How many times the model was built (the tests count them).
    public private(set) var builds = 0
    /// What the last build cost.
    public private(set) var lastBuild: Duration = .zero
    private var key: Key?

    public init() {}

    /// What the model depends on, read from the window's state (cheap: the scene of the caret is a binary search).
    public static func key(of session: SessionModel) -> Key {
        Key(
            scene: session.currentScene.map { "\($0.id)@\($0.offset)" }, analysis: session.analysisRevision,
            project: session.projectRevision, member: session.isProjectMember)
    }

    /// Rebuilds the model when its key changed; nothing otherwise.
    public func update(from session: SessionModel) {
        let next = Self.key(of: session)
        guard next != key else { return }
        key = next
        let start = ContinuousClock.now
        builds += 1
        if session.isProjectMember, let scene = session.currentScene {
            model = ContextModel.build(
                scene: scene, scriptPath: session.projectScriptPath, index: session.bibleIndex, bible: session.bible,
                canon: session.canon, ideas: session.ideas)
        } else {
            model = nil
        }
        lastBuild = ContinuousClock.now - start
    }
}
