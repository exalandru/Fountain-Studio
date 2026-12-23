import Foundation

// Read aloud: what is read, in which order, by whom, and how a parenthetical directs it. Pure: derived from the parse
// (I4), never from the text storage, and nothing here changes the script (R4).

/// A direction taken from a parenthetical, in a small neutral vocabulary. Each speech provider writes it its own way.
public enum ReadingCue: String, Sendable, CaseIterable {
    case angry, sad, happy, excited, anxious, calm, tired, surprised, sarcastic, amused, curious, frustrated
    case whisper, shout, slow, fast, pause, sigh, laugh, cry
}

/// One thing to read with one voice.
public struct ReadingUnit: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case heading, action, dialogue, lyrics, transition, centered
        /// A character name announced by the narrator (only with `announceNames`); not part of the script's flow.
        case name
    }

    public var kind: Kind
    /// The character whose voice reads it (the cue without extensions); nil for the narrator.
    public var speaker: String?
    /// The script's own words: emphasis marks, notes and boneyard removed, whitespace runs as one space (R5).
    public var text: String
    /// From the parentheticals above it. A parenthetical that matches nothing leaves no trace here.
    public var cues: [ReadingCue]
    /// UTF-16 offsets of the element in the source.
    public var range: SourceRange
    /// 1-based index of the scene; nil before the first scene heading.
    public var scene: Int?

    public init(kind: Kind, speaker: String? = nil, text: String, cues: [ReadingCue] = [], range: SourceRange, scene: Int? = nil) {
        self.kind = kind
        self.speaker = speaker
        self.text = text
        self.cues = cues
        self.range = range
        self.scene = scene
    }
}

public struct ReadingOptions: Sendable, Equatable {
    /// Only what characters say or sing.
    public var dialogueOnly: Bool
    /// The narrator says the character's name before each speech.
    public var announceNames: Bool

    public init(dialogueOnly: Bool = false, announceNames: Bool = false) {
        self.dialogueOnly = dialogueOnly
        self.announceNames = announceNames
    }
}

/// The units of the whole screenplay, in script order (dual dialogue: one speaker after the other). Never read: the title
/// page, notes, boneyard, sections, synopses, page breaks, parentheticals, cue extensions.
public func readingUnits(_ screenplay: Screenplay, options: ReadingOptions = ReadingOptions()) -> [ReadingUnit] {
    var units: [ReadingUnit] = []
    var speaker: String?
    var cues: [ReadingCue] = []
    // The line a speech continues on: a cue's block ends at the first gap.
    var nextLine = -1
    var scene = 0

    for element in screenplay.elements {
        let inSpeech = speaker != nil && element.line == nextLine
        func add(_ kind: ReadingUnit.Kind, _ who: String?, _ text: String, _ cues: [ReadingCue] = []) {
            if text.isEmpty { return }
            units.append(ReadingUnit(kind: kind, speaker: who, text: text, cues: cues, range: element.range, scene: scene == 0 ? nil : scene))
        }
        switch element.kind {
        case .character:
            let name = (element.character ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            speaker = name.isEmpty ? nil : name
            cues = []
            nextLine = element.line + element.lineCount
            if options.announceNames, speaker != nil { add(.name, nil, announced(name)) }
        case .parenthetical:
            for cue in readingCues(element.text) where !cues.contains(cue) { cues.append(cue) }
            if inSpeech { nextLine = element.line + element.lineCount }
        case .dialogue, .lyrics:
            let who = inSpeech ? speaker : element.speaker
            let kind: ReadingUnit.Kind = element.kind == .lyrics ? .lyrics : .dialogue
            if !options.dialogueOnly || who != nil { add(kind, who, spokenText(element), cues) }
            cues = []
            if inSpeech { nextLine = element.line + element.lineCount } else if element.kind == .lyrics { speaker = nil }
        case .sceneHeading, .action, .transition, .centered:
            speaker = nil
            cues = []
            if element.kind == .sceneHeading { scene += 1 }
            if options.dialogueOnly { continue }
            let kind: ReadingUnit.Kind =
                switch element.kind {
                case .sceneHeading: .heading
                case .transition: .transition
                case .centered: .centered
                default: .action
                }
            add(kind, nil, spokenText(element))
        case .section, .synopsis, .note, .boneyard, .pageBreak:
            speaker = nil
            cues = []
        }
    }
    return units
}

private func spokenText(_ element: Element) -> String {
    let plain = element.inline.map(\.text).joined()
    return plain.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
        .joined(separator: " ")
        .replacingOccurrences(of: "\u{FEFF}", with: "")
}

/// A name written in capitals is said as a name, not spelled out.
private func announced(_ name: String) -> String {
    name == name.uppercased() ? name.capitalized : name
}

// MARK: Directions

private let cueTerms: [ReadingCue: [String]] = [
    .angry: ["angry", "angrily", "furious", "furiously", "en colère", "avec colère", "furieux", "furieuse", "fâché", "fâchée"],
    .sad: ["sad", "sadly", "triste", "tristement"],
    .happy: ["happy", "happily", "cheerful", "cheerfully", "joyful", "joyeux", "joyeuse", "heureux", "heureuse", "joyeusement", "gaiement"],
    .excited: ["excited", "excitedly", "excité", "excitée", "enthusiastic", "enthousiaste"],
    .anxious: ["anxious", "anxiously", "nervous", "nervously", "worried", "anxieux", "anxieuse", "nerveux", "nerveuse", "nerveusement", "inquiet", "inquiète"],
    .calm: ["calm", "calmly", "calme", "calmement"],
    .tired: ["tired", "exhausted", "weary", "wearily", "fatigué", "fatiguée", "épuisé", "épuisée", "las", "lasse"],
    .surprised: ["surprised", "surpris", "surprise", "étonné", "étonnée"],
    .sarcastic: ["sarcastic", "sarcastically", "ironic", "ironically", "sarcastique", "ironique", "ironiquement"],
    .amused: ["amused", "amusé", "amusée"],
    .curious: ["curious", "curiously", "curieux", "curieuse"],
    .frustrated: ["frustrated", "annoyed", "frustré", "frustrée", "agacé", "agacée"],
    .whisper: ["whisper", "whispers", "whispering", "whispered", "in a whisper", "sotto voce", "chuchotant", "chuchote", "en chuchotant", "à voix basse", "tout bas", "murmure", "murmurant"],
    .shout: ["shout", "shouts", "shouting", "yells", "yelling", "screaming", "crie", "criant", "en criant", "hurle", "hurlant"],
    .slow: ["slowly", "lentement"],
    .fast: ["quickly", "fast", "rapidly", "vite", "rapidement"],
    .pause: ["pause", "beat", "a beat", "un temps", "temps", "silence", "un silence"],
    .sigh: ["sigh", "sighs", "sighing", "soupir", "soupire", "soupirant", "avec un soupir"],
    .laugh: ["laugh", "laughs", "laughing", "rit", "riant", "en riant"],
    .cry: ["crying", "cries", "sobbing", "pleure", "pleurant", "en pleurant", "en larmes"],
]

private let cueByTerm: [String: ReadingCue] = {
    var out: [String: ReadingCue] = [:]
    for (cue, terms) in cueTerms { for term in terms { out[foldDiacritics(term)] = cue } }
    return out
}()

private let intensifiers = ["very ", "really ", "a bit ", "slightly ", "still ", "almost ", "très ", "un peu ", "presque ", "toujours "].map(foldDiacritics)

/// The cues of a parenthetical. A whole part ("angry", "à voix basse") must be a known term, so that "not angry" or
/// "to the angry man" directs nothing.
public func readingCues(_ parenthetical: String) -> [ReadingCue] {
    var folded = foldDiacritics(stripEmphasis(parenthetical))
    for joiner in [" AND ", " ET ", " THEN ", " PUIS ", " BUT ", " MAIS "] { folded = folded.replacingOccurrences(of: joiner, with: ",") }
    var out: [ReadingCue] = []
    for part in folded.split(whereSeparator: { "(),;/.…!?—–".contains($0) }) {
        var term = part.split(separator: " ").joined(separator: " ")
        while let lead = intensifiers.first(where: { term.hasPrefix($0) }) { term = String(term.dropFirst(lead.count)) }
        if let cue = cueByTerm[term], !out.contains(cue) { out.append(cue) }
    }
    return out
}
