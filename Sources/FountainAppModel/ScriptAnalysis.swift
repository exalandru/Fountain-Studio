import FountainCore
import Foundation

/// A scene row of the navigator (also the palette's scene entries and the inspector's scene).
public struct OutlineScene: Sendable, Equatable, Identifiable {
    public var id: String
    /// 0-based position in the screenplay.
    public var index: Int
    public var number: String
    /// Title-cased location without INT. / EXT. and time of day: "City Street".
    public var title: String
    public var heading: String
    public var synopsis: String
    public var intExtLabel: String
    public var timeLabel: String
    public var colour: SceneColourKind
    /// Length as the mockup shows it: "2/8", "1 3/8", "2".
    public var length: String
    public var eighths: Int
    public var pages: Double
    /// Label of the page the scene starts on ("2", "12A").
    public var page: String
    /// UTF-16 offset of the heading, where a click puts the caret.
    public var offset: Int
    /// UTF-16 end of the scene (exclusive), the next scene starts there or the text ends.
    public var end: Int
    public var characters: [SceneCharacter]
    public var notes: [String]
    /// The first action line of the scene (white space collapsed, at most `sampleLength` units), empty when it has none.
    /// The peek of a location shows it (plan step 5).
    public var action: String = ""
}

public struct SceneCharacter: Sendable, Equatable {
    public var name: String
    public var lines: Int
    /// The first dialogue lines the character speaks in the scene, in order (at most `sampleCount`, white space collapsed,
    /// at most `sampleLength` units each): the real lines the peek and the Context tab quote (plan step 5).
    public var samples: [String] = []

    /// Dialogue lines kept per character and scene, and their length: the index holds samples, not the script.
    public static let sampleCount = 3
    public static let sampleLength = 240

    static func sample(_ text: String) -> String {
        let one = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return one.utf16.count > sampleLength ? String(decoding: Array(one.utf16.prefix(sampleLength)), as: UTF16.self) : one
    }
}

public struct OutlineSection: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var synopsis: String
    public var depth: Int
    public var offset: Int
}

public enum OutlineItem: Sendable, Equatable, Identifiable {
    case section(OutlineSection)
    case scene(OutlineScene)
    public var id: String {
        switch self {
        case .section(let s): return "section-" + s.id
        case .scene(let s): return "scene-" + s.id
        }
    }
}

public struct OutlineCharacter: Sendable, Equatable, Identifiable {
    public var name: String
    public var speeches: Int
    public var scenes: Int
    /// Where the first cue starts (UTF-16).
    public var firstOffset: Int
    public var id: String { name }
}

public struct OutlineLocation: Sendable, Equatable, Identifiable {
    public var name: String
    public var count: Int
    public var mixed: Bool
    public var firstOffset: Int
    public var id: String { name }
}

/// Core statistics as the Stats tab and the status bar show them.
public struct StatsSummary: Sendable, Equatable {
    public var pages = 0
    public var minutes = 0
    public var scenes = 0
    public var words = 0
    public var characters = 0
    public var locations = 0
    public init() {}

    /// The five tags of the mockup's Stats tab, already formatted.
    public var tags: [String] {
        [
            Loc.count("stats.pages", pages),
            "≈ " + Loc.format("stats.minutes", minutes),
            Loc.count("stats.scenes", scenes),
            Loc.format("stats.words", Self.grouped(words)),
            Loc.count("stats.characters", characters),
        ]
    }

    public static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale.current
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }
}

/// Everything the shell derives from the text (I4: recomputed from it, never stored on its own).
/// Pure and `Sendable`: computed off the main actor from a snapshot of the lexed document.
public struct ScriptAnalysis: Sendable, Equatable {
    public var items: [OutlineItem] = []
    public var scenes: [OutlineScene] = []
    public var characters: [OutlineCharacter] = []
    public var locations: [OutlineLocation] = []
    public var stats = StatsSummary()
    /// The Stats tab: the Core statistics of the same pagination, with the figures the tab derives from them.
    public var digest = StatsDigest()
    /// The Core statistics themselves (what Export CSV / JSON write); nil before the first analysis.
    public var statistics: ScreenplayStatistics?
    /// Page label and start offset, per page.
    public var pageLabels: [String] = []
    public var pageStarts: [Int] = []
    public var title: String = ""
    public var subtitle: String = ""

    public init() {}

    public init(document: LexDocument, format: PageFormat = .letter, colourMode: SceneColourMode = .intExt, minutesPerPage: Double = 1) {
        self.init(screenplay: parseScreenplay(document), format: format, colourMode: colourMode, minutesPerPage: minutesPerPage)
    }

    public init(text: String, format: PageFormat = .letter, colourMode: SceneColourMode = .intExt, minutesPerPage: Double = 1) {
        self.init(screenplay: parseScreenplay(text), format: format, colourMode: colourMode, minutesPerPage: minutesPerPage)
    }

    public init(screenplay sp: Screenplay, format: PageFormat = .letter, colourMode: SceneColourMode = .intExt, minutesPerPage: Double = 1) {
        let result = calculateStatistics(sp, format: format, minutesPerPage: minutesPerPage)
        let pagination = result.pagination
        let st = result.statistics

        var summary = StatsSummary()
        summary.pages = st.pageCount
        summary.minutes = Int(st.estimatedMinutes.rounded())
        summary.scenes = st.sceneCount
        summary.words = st.wordCount
        summary.characters = st.characterCount
        summary.locations = st.locationCount
        stats = summary

        pageLabels = pagination.pages.map(\.number)
        pageStarts = pagination.pages.map(\.range.from)

        var rows: [OutlineScene] = []
        for (i, scene) in sp.scenes.enumerated() {
            let end = i + 1 < sp.scenes.count ? sp.scenes[i + 1].range.from : scene.range.to
            let eighths = i < st.scenes.count ? st.scenes[i].eighths : 1
            let pages = i < st.scenes.count ? st.scenes[i].pages : 0
            let pageIndex = i < pagination.scenePages.count ? pagination.scenePages[i] : 0
            var lines: [String: Int] = [:]
            var order: [String] = []
            var samples: [String: [String]] = [:]
            for e in scene.elements where e.kind == .dialogue {
                guard let speaker = e.speaker, !speaker.isEmpty else { continue }
                if lines[speaker] == nil { order.append(speaker) }
                lines[speaker, default: 0] += max(e.lineCount, 1)
                if samples[speaker, default: []].count < SceneCharacter.sampleCount {
                    let one = SceneCharacter.sample(e.text)
                    if !one.isEmpty { samples[speaker, default: []].append(one) }
                }
            }
            // A character who only has a cue still belongs to the scene.
            for e in scene.elements where e.kind == .character {
                let n = (e.character ?? "").trimmingCharacters(in: .whitespaces)
                if !n.isEmpty, lines[n] == nil { order.append(n); lines[n] = 0 }
            }
            let notes = sp.annotations.filter {
                $0.kind == .note && $0.range.from >= scene.range.from && $0.range.from < end
            }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            rows.append(
                OutlineScene(
                    id: scene.id, index: i, number: scene.number,
                    title: Self.sceneTitle(scene), heading: scene.heading, synopsis: scene.synopsis ?? "",
                    intExtLabel: scene.intExt?.rawValue ?? "", timeLabel: scene.timeOfDay.map(Self.titleCase) ?? "",
                    colour: sceneColourKind(intExt: scene.intExt, timeOfDay: scene.timeOfDay, mode: colourMode),
                    length: Self.eighthsLabel(eighths), eighths: eighths, pages: pages,
                    page: pageIndex < pageLabels.count ? pageLabels[pageIndex] : "1",
                    offset: scene.range.from, end: end,
                    characters: order.map { SceneCharacter(name: $0, lines: lines[$0] ?? 0, samples: samples[$0] ?? []) }, notes: notes,
                    action: scene.elements.first { $0.kind == .action }.map { SceneCharacter.sample($0.text) } ?? ""))
        }
        scenes = rows

        var all: [(offset: Int, item: OutlineItem)] = rows.map { ($0.offset, .scene($0)) }
        func flatten(_ s: SectionNode) {
            all.append((s.range.from, .section(OutlineSection(id: s.id, title: s.title, synopsis: s.synopsis ?? "", depth: s.depth, offset: s.range.from))))
            s.children.forEach(flatten)
        }
        sp.sections.forEach(flatten)
        // Sections sort before a scene that starts at the same offset (never the case in practice).
        items = all.enumerated().sorted { ($0.element.offset, $0.offset) < ($1.element.offset, $1.offset) }.map(\.element.item)

        characters = sp.characters.values.map { c in
            let first = c.sceneIndexes.first.flatMap { $0 < rows.count ? rows[$0].offset : nil } ?? 0
            return OutlineCharacter(name: c.name, speeches: c.speeches, scenes: c.sceneIndexes.count, firstOffset: first)
        }
        locations = sp.locations.values.map { l in
            let first = l.sceneIndexes.first.flatMap { $0 < rows.count ? rows[$0].offset : nil } ?? 0
            return OutlineLocation(name: l.name, count: l.count, mixed: l.mixed, firstOffset: first)
        }

        digest = StatsDigest(statistics: st, scenes: rows, items: items, characters: characters)
        statistics = st

        title = sp.titlePage.fields["title"]?.first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let draft = sp.titlePage.fields["revision"]?.first ?? sp.titlePage.fields["draft date"]?.first ?? ""
        subtitle = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Lookups

    /// Index of the scene that contains `offset` (the last one starting at or before it), nil before the first.
    public func sceneIndex(at offset: Int) -> Int? {
        var lo = 0, hi = scenes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if scenes[mid].offset <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    /// 0-based index of the page that contains `offset`.
    public func pageIndex(at offset: Int) -> Int {
        var lo = 0, hi = pageStarts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if pageStarts[mid] <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(lo - 1, 0)
    }

    // MARK: Formatting (the mockup's helpers)

    /// `title(h)` of the mockup: location, title-cased.
    public static func sceneTitle(_ scene: Scene) -> String {
        let base = scene.location.trimmingCharacters(in: .whitespaces)
        return titleCase(base.isEmpty ? scene.heading : base)
    }

    static func titleCase(_ s: String) -> String {
        var out = ""
        var start = true
        for ch in s.lowercased() {
            out.append(start ? Character(String(ch).uppercased()) : ch)
            start = ch == " "
        }
        return out
    }

    /// `pg(e)` of the mockup.
    public static func eighthsLabel(_ e: Int) -> String {
        if e < 8 { return "\(e)/8" }
        return e % 8 == 0 ? "\(e / 8)" : "\(e / 8) \(e % 8)/8"
    }
}
