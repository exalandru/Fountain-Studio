import FountainCore
import Foundation

// The four speech APIs. An adapter describes a request and reads an answer; it never performs I/O. Only documented
// fields are sent, and only documented tags are written: a cue a provider cannot act is left out.

protocol SpeechAdapter: Sendable {
    func speakPlan(_ request: SpeechRequest, key: String) -> RequestPlan
    /// The clip inside a successful answer.
    func audio(_ body: Data) throws -> Data
    func voicesPlan(token: String?, key: String) -> RequestPlan
    func voices(_ json: OrderedMap<JSONValue>) throws -> (voices: [SpeechVoice], next: String?)
}

/// The script's text with every character a provider could read as markup replaced: "[..]" tags, "<..>" tags and
/// "|..|" overlaps. The words stay.
func neutralisedSpeechText(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        switch scalar {
        case "[", "<": out.append("(")
        case "]", ">": out.append(")")
        case "|": out.append(" ")
        default: out.append(scalar)
        }
    }
    return String(out)
}

private func object(_ pairs: [(String, JSONValue)]) -> JSONValue { .object(aiMap(pairs)) }

private func post(_ url: String, _ headers: [String: String], _ pairs: [(String, JSONValue)]) -> RequestPlan {
    var headers = headers
    headers["Content-Type"] = "application/json"
    return RequestPlan(method: .post, url: url, headers: headers, body: compactJSON(object(pairs)))
}

private func bearer(_ key: String) -> [String: String] { key.isEmpty ? [:] : ["Authorization": "Bearer \(key)"] }

private func queryValue(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
}

private func parsed(_ body: Data) -> OrderedMap<JSONValue>? { (try? JSONValue.parse(String(decoding: body, as: UTF8.self)))?.objectValue }

private func base64Audio(_ value: String?) throws -> Data {
    guard let value, let data = Data(base64Encoded: value) else { throw SpeechError(.badAnswer) }
    return data
}

private func list(_ json: OrderedMap<JSONValue>, _ key: String) throws -> [OrderedMap<JSONValue>] {
    guard let items = json[key]?.arrayValue else { throw SpeechError(.badAnswer) }
    return items.compactMap(\.objectValue)
}

// MARK: Mistral

struct MistralSpeech: SpeechAdapter {
    private let base = SpeechProvider.mistral.officialAddress!

    /// Documented risk: after an emotion or pace tag a long sentence can end the audio early, at a comma. Past this
    /// many characters in the first sentence neither is sent. The value is to be tuned by listening.
    static let longestTaggedSentence = 120

    private func firstSentence(_ text: String) -> Substring {
        var i = text.startIndex
        while i < text.endIndex {
            let next = text.index(after: i)
            if ".!?…".contains(text[i]), next == text.endIndex || text[next].isWhitespace { return text[..<next] }
            i = next
        }
        return text[...]
    }

    /// Documented limit: one emotion and one pace for the same words. The first of each is kept.
    private func tags(_ cues: [ReadingCue], text: String) -> String {
        var emotion = "", pace = "", sounds = ""
        for cue in cues {
            switch cue {
            case .angry, .sad, .happy, .excited, .anxious, .calm, .tired, .surprised, .sarcastic, .amused, .curious, .frustrated:
                if emotion.isEmpty { emotion = "[emotion=\(cue.rawValue)]" }
            case .slow, .fast: if pace.isEmpty { pace = "[pace=\(cue.rawValue)]" }
            case .pause, .sigh, .laugh: sounds += "[\(cue.rawValue)]"
            case .whisper, .shout, .cry: break
            }
        }
        if firstSentence(text).count > Self.longestTaggedSentence { return sounds }
        return emotion + pace + sounds
    }

    func speakPlan(_ r: SpeechRequest, key: String) -> RequestPlan {
        var body: [(String, JSONValue)] = [
            ("model", .string(r.model)), ("input", .string(tags(r.cues, text: r.text) + neutralisedSpeechText(r.text))), ("voice_id", .string(r.voice)),
            ("response_format", .string("wav")), ("watermarking", .bool(true)),
        ]
        if let language = r.language { body.append(("language", .string(language))) }
        return post(base + "/v1/audio/speech", bearer(key), body)
    }

    func audio(_ body: Data) throws -> Data { try base64Audio(parsed(body)?["audio_data"]?.stringValue) }

    func voicesPlan(token: String?, key: String) -> RequestPlan {
        let cursor = token.map { "&page_token=" + queryValue($0) } ?? ""
        return RequestPlan(method: .get, url: base + "/v2/audio/voices?page_size=100" + cursor, headers: bearer(key))
    }

    func voices(_ json: OrderedMap<JSONValue>) throws -> (voices: [SpeechVoice], next: String?) {
        let voices = try list(json, "data").compactMap { item -> SpeechVoice? in
            // A preset has a slug; a saved voice only an id.
            guard let id = item["slug"]?.stringValue ?? item["id"]?.stringValue else { return nil }
            let languages = item["languages"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let detail = [languages.joined(separator: ", "), item["gender"]?.stringValue ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            return SpeechVoice(id: id, name: item["name"]?.stringValue ?? id, detail: detail, languages: languages)
        }
        return (voices, json["next_page_token"]?.stringValue)
    }
}

// MARK: ElevenLabs

struct ElevenLabsSpeech: SpeechAdapter {
    private let base = SpeechProvider.elevenlabs.officialAddress!

    private func headers(_ key: String) -> [String: String] { key.isEmpty ? [:] : ["xi-api-key": key] }

    /// Audio tags exist from v3 on; an older model would say them.
    private func tags(_ cues: [ReadingCue], model: String) -> String {
        guard model.hasPrefix("eleven_v3") || model.hasPrefix("eleven_v4") else { return "" }
        return cues.compactMap { cue -> String? in
            switch cue {
            case .angry: "[angry]"
            case .sad: "[sad]"
            case .happy: "[happy]"
            case .excited: "[excited]"
            case .anxious: "[nervously]"
            case .surprised: "[surprised]"
            case .sarcastic: "[sarcastic]"
            case .curious: "[curious]"
            case .frustrated: "[frustrated]"
            case .amused: "[chuckles]"
            case .whisper: "[whispers]"
            case .shout: "[shouting]"
            case .sigh: "[sighs]"
            case .laugh: "[laughs]"
            case .cry: "[crying]"
            case .pause: "[short pause]"
            case .calm, .tired, .slow, .fast: nil
            }
        }.map { $0 + " " }.joined()
    }

    func speakPlan(_ r: SpeechRequest, key: String) -> RequestPlan {
        var body: [(String, JSONValue)] = [
            ("text", .string(tags(r.cues, model: r.model) + neutralisedSpeechText(r.text))), ("model_id", .string(r.model)),
        ]
        // Documented as unsupported by the multilingual v2 models.
        if let language = r.language, !r.model.contains("multilingual_v2") { body.append(("language_code", .string(language))) }
        return post(base + "/v1/text-to-speech/" + queryValue(r.voice) + "?output_format=mp3_44100_128", headers(key), body)
    }

    func audio(_ body: Data) throws -> Data { body }

    func voicesPlan(token: String?, key: String) -> RequestPlan {
        let cursor = token.map { "&next_page_token=" + queryValue($0) } ?? ""
        return RequestPlan(method: .get, url: base + "/v2/voices?page_size=100&include_total_count=false" + cursor, headers: headers(key))
    }

    func voices(_ json: OrderedMap<JSONValue>) throws -> (voices: [SpeechVoice], next: String?) {
        let voices = try list(json, "voices").compactMap { item -> SpeechVoice? in
            guard let id = item["voice_id"]?.stringValue else { return nil }
            let labels = item["labels"]?.objectValue
            let verified = item["verified_languages"]?.arrayValue?.first?.objectValue?["language"]?.stringValue
            let facts = ["accent", "gender", "description"].compactMap { labels?[$0]?.stringValue }.filter { !$0.isEmpty }
            return SpeechVoice(
                id: id, name: item["name"]?.stringValue ?? id, detail: facts.joined(separator: " · "),
                language: labels?["language"]?.stringValue ?? verified)
        }
        return (voices, json["has_more"]?.boolValue == true ? json["next_page_token"]?.stringValue : nil)
    }
}

// MARK: Google Gemini

struct GeminiSpeech: SpeechAdapter {
    private let base = SpeechProvider.google.officialAddress!

    private func headers(_ key: String) -> [String: String] { key.isEmpty ? [:] : ["x-goog-api-key": key] }

    func speakPlan(_ r: SpeechRequest, key: String) -> RequestPlan {
        var part: [(String, JSONValue)] = [("text", .string(neutralisedSpeechText(r.text)))]
        let style = speechStyle(r.cues)
        if !style.isEmpty { part.append(("speech_metadata", object([("style", .string(style))]))) }
        let model = r.model.hasPrefix("models/") ? String(r.model.dropFirst(7)) : r.model
        return post(
            base + "/v1beta/models/" + queryValue(model) + ":generateContent", headers(key),
            [
                ("contents", .array([object([("role", .string("user")), ("parts", .array([object(part)]))])])),
                (
                    "generationConfig",
                    object([
                        ("responseModalities", .array([.string("AUDIO")])),
                        ("speechConfig", object([("voiceConfig", object([("voice", .string(r.voice))]))])),
                    ])
                ),
            ])
    }

    /// A complete WAV file (the unary default).
    func audio(_ body: Data) throws -> Data {
        let parts = parsed(body)?["candidates"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["parts"]?.arrayValue
        return try base64Audio(parts?.lazy.compactMap { $0.objectValue?["inlineData"]?.objectValue?["data"]?.stringValue }.first)
    }

    // The documentation names the fields in snake case and shows no raw answer; this API usually answers in camel case.
    func voicesPlan(token: String?, key: String) -> RequestPlan {
        let cursor = token.map { "&page_token=" + queryValue($0) } ?? ""
        return RequestPlan(method: .get, url: base + "/v1beta/voices?page_size=1000" + cursor, headers: headers(key))
    }

    func voices(_ json: OrderedMap<JSONValue>) throws -> (voices: [SpeechVoice], next: String?) {
        let voices = try list(json, "voices").compactMap { item -> SpeechVoice? in
            guard let id = item["id"]?.stringValue else { return nil }
            let facts = ["accent", "gender", "persona"].compactMap { item[$0]?.stringValue }.filter { !$0.isEmpty }
            return SpeechVoice(
                id: id, name: (item["display_name"] ?? item["displayName"])?.stringValue ?? id, detail: facts.joined(separator: " · "),
                language: (item["language_code"] ?? item["languageCode"])?.stringValue)
        }
        return (voices, (json["next_page_token"] ?? json["nextPageToken"])?.stringValue)
    }
}

/// Plain words for the providers that take a description of the delivery. A pause has none.
func speechStyle(_ cues: [ReadingCue]) -> String {
    cues.compactMap { cue -> String? in
        switch cue {
        case .angry: "angry tone"
        case .sad, .happy, .excited, .anxious, .calm, .tired, .surprised, .sarcastic, .amused, .curious, .frustrated: cue.rawValue
        case .whisper: "whispers"
        case .shout: "shouting"
        case .slow: "speaking slowly"
        case .fast: "speaking rapidly"
        case .sigh: "sighing"
        case .laugh: "laughing"
        case .cry: "crying"
        case .pause: nil
        }
    }.joined(separator: ", ")
}

// MARK: A server of the author's (OpenAI-style /v1/audio/speech)

struct LocalSpeech: SpeechAdapter {
    var address: String
    var model: String

    func speakPlan(_ r: SpeechRequest, key: String) -> RequestPlan {
        var body: [(String, JSONValue)] = [("model", .string(r.model)), ("input", .string(neutralisedSpeechText(r.text)))]
        if !r.voice.isEmpty { body.append(("voice", .string(r.voice))) }
        let style = speechStyle(r.cues)
        if !style.isEmpty { body.append(("instructions", .string(style))) }
        body.append(("response_format", .string("wav")))
        return post(joinPath(address, "/v1", "/audio/speech"), bearer(key), body)
    }

    func audio(_ body: Data) throws -> Data { body }

    func voicesPlan(token: String?, key: String) -> RequestPlan {
        RequestPlan(method: .get, url: joinPath(address, "/v1", "/audio/voices") + "?model=" + queryValue(model), headers: bearer(key))
    }

    func voices(_ json: OrderedMap<JSONValue>) throws -> (voices: [SpeechVoice], next: String?) {
        guard let names = json["voices"]?.arrayValue else { throw SpeechError(.badAnswer) }
        return (names.compactMap(\.stringValue).map { SpeechVoice(id: $0, name: $0) }, nil)
    }
}
