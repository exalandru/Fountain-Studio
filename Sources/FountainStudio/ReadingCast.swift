import FountainAI
import FountainAppModel
import FountainCore
import Foundation

// Who reads with which voice, and where a choice is kept: on the character's sheet (one project undo step), else in
// `script.json`. Suggestions are computed each time and never written.

/// A speaker of the script; `name` "" is the narrator.
struct ReadingRole: Equatable, Identifiable {
    var name: String
    var lines: Int
    var id: String { name }
}

/// The narrator, then the characters, the most talkative first (ties: first heard).
func readingRoles(_ units: [ReadingUnit]) -> [ReadingRole] {
    var order: [String] = []
    var count: [String: Int] = [:]
    for unit in units {
        guard let speaker = unit.speaker else { continue }
        let key = BibleModel.key(speaker)
        if count[key] == nil { order.append(key) }
        count[key, default: 0] += 1
    }
    let sorted = order.enumerated().sorted { a, b in count[a.element]! != count[b.element]! ? count[a.element]! > count[b.element]! : a.offset < b.offset }
    return [ReadingRole(name: "", lines: 0)] + sorted.map { ReadingRole(name: $0.element, lines: count[$0.element]!) }
}

struct ReadingCast: Equatable {
    /// Voice id by role name ("" the narrator). A role without one reads with the server's own voice.
    var voices: [String: String] = [:]
    var chosen: Set<String> = []
    /// Roles whose stored voice the provider no longer lists: they read with the suggestion; the choice is kept.
    var missing: [String: String] = [:]

    static func resolve(roles: [String], voices: [SpeechVoice], chosen: [String: String], language: String?) -> ReadingCast {
        var cast = ReadingCast()
        let listed = Set(voices.map(\.id))
        var valid: [String: String] = [:]
        for (role, voice) in chosen {
            if voices.isEmpty || listed.contains(voice) { valid[role] = voice } else { cast.missing[role] = voice }
        }
        // The Mac's old synthetic family is only suggested when the language has nothing else.
        let natural = voices.filter { voice in
            !voice.id.contains(".eloquence.") && language.map { voice.language?.lowercased().hasPrefix($0) == true } ?? true
        }
        cast.voices = suggestedVoices(for: roles, voices: natural.isEmpty ? voices : natural, chosen: valid, language: language)
        if voices.isEmpty { cast.voices = valid }
        cast.chosen = Set(valid.keys)
        return cast
    }
}

extension FountainDocument {
    /// The character sheet of the project that covers `name` (its name or an alias).
    func readingSheet(for name: String) -> BibleEntry? {
        guard !name.isEmpty, let bible = projectSession?.bible else { return nil }
        let key = BibleModel.key(name)
        return bible.entries.first { $0.kind == .character && BibleModel.covered($0).contains(key) }
    }

    func chosenReadingVoice(_ role: String, provider: SpeechProvider) -> String? {
        if let voice = readingSheet(for: role)?.readingVoices[provider.rawValue] { return voice }
        return companions.project.readingVoices[BibleModel.key(role)]?[provider.rawValue]
    }

    func chosenReadingVoices(_ roles: [String], provider: SpeechProvider) -> [String: String] {
        var out: [String: String] = [:]
        for role in roles { out[role] = chosenReadingVoice(role, provider: provider) }
        return out
    }

    /// Keeps (nil: forgets) the author's choice. False when nothing could be written (read-only project).
    @discardableResult
    func setReadingVoice(_ voice: String?, role: String, provider: SpeechProvider) -> Bool {
        let key = BibleModel.key(role)
        let sheet = readingSheet(for: role)
        var done = true
        if let sheet, sheet.readingVoices[provider.rawValue] != voice {
            done = editBible("bible.undo.readingVoice") { bible in
                guard let i = bible.entries.firstIndex(where: { $0.id == sheet.id }) else { return false }
                bible.entries[i].readingVoices[provider.rawValue] = voice
                bible.entries[i].updatedAt = BibleEdits.now()
                return true
            }
        }
        // Without a sheet the choice lives with the script; with one, only a leftover there is cleared.
        if sheet == nil || voice == nil, companions.project.readingVoices[key]?[provider.rawValue] != (sheet == nil ? voice : nil) {
            do {
                try updateCompanions { set in
                    var chosen = set.project.readingVoices[key] ?? OrderedMap<String>()
                    chosen[provider.rawValue] = voice
                    set.project.readingVoices[key] = chosen.isEmpty ? nil : chosen
                    return .project
                }
            } catch {
                done = false
            }
        }
        return done
    }
}
