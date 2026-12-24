import FountainAI
import FountainAppModel
import FountainCore
import Foundation
import NaturalLanguage

// The voices offered before the author chooses. Computed each time, never written.

/// ISO 639-1 code of the language the script is mostly written in; nil when it cannot be told.
func scriptLanguage(_ units: [ReadingUnit]) -> String? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(String(units.map(\.text).joined(separator: "\n").prefix(20_000)))
    guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
    return String(language.rawValue.prefix { $0 != "-" })
}

/// The name of `language` when the voices say which languages they speak and none of them speaks it: the script is then
/// read by voices of other languages.
func unspokenLanguage(_ language: String?, voices: [SpeechVoice]) -> String? {
    guard let language, voices.contains(where: { !$0.languages.isEmpty }), !voices.contains(where: { $0.speaks(language) }) else { return nil }
    // In the interface's language (the catalog says which), not always that of the Mac's region settings.
    return Locale(identifier: Loc.string("interface.language")).localizedString(forLanguageCode: language) ?? language
}

/// A voice id for each of `speakers` ("" is the narrator; in the order given). What the author chose is kept; the others
/// get, among the voices of `language` (all of them when none), the least used one, ties going to the smallest id. Same
/// input, same answer. Empty when there is no voice.
func suggestedVoices(for speakers: [String], voices: [SpeechVoice], chosen: [String: String] = [:], language: String?) -> [String: String] {
    let speaking = voices.filter { voice in language.map { voice.speaks($0) } ?? false }
    let pool = (speaking.isEmpty ? voices : speaking).map(\.id).sorted()
    var used: [String: Int] = [:]
    var out: [String: String] = [:]
    for speaker in speakers where out[speaker] == nil {
        if let voice = chosen[speaker] {
            out[speaker] = voice
            used[voice, default: 0] += 1
        }
    }
    for speaker in speakers where out[speaker] == nil {
        // `min` keeps the first of equals: the pool is sorted.
        guard let voice = pool.min(by: { used[$0, default: 0] < used[$1, default: 0] }) else { break }
        out[speaker] = voice
        used[voice, default: 0] += 1
    }
    return out
}
