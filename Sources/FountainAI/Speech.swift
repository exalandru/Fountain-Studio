import FountainCore
import Foundation

// Speech: the providers that read the script, their requests and answers, and what can go wrong. A request is described
// here and sent through the same `AiTransport` as every other one (no redirect, a command name required).

public enum SpeechProvider: String, Sendable, CaseIterable, Codable {
    case mistral, elevenlabs, google, local
    /// The voices of macOS: rendered in the app, nothing is sent.
    case mac

    /// The models offered for the provider, the default first. Empty for a local server (its own list) and the Mac.
    public var models: [String] {
        switch self {
        case .mistral: ["voxtral-mini-tts-3-1", "voxtral-mini-tts-3-0"]
        case .elevenlabs: ["eleven_v4", "eleven_v3", "eleven_multilingual_v2", "eleven_flash_v2_5"]
        case .google: ["gemini-3.8-flash-tts", "gemini-3.8-flash-lite-tts"]
        case .local, .mac: []
        }
    }

    /// The only address an online provider is called at; nil for the local server (set by the author) and the Mac.
    public var officialAddress: String? {
        switch self {
        case .mistral: "https://api.mistral.ai"
        case .elevenlabs: "https://api.elevenlabs.io"
        case .google: "https://generativelanguage.googleapis.com"
        case .local, .mac: nil
        }
    }

    public var keyRequired: Bool { officialAddress != nil }

    /// The helpers' provider of the same account, whose key can serve here.
    public var helpersKind: ProviderKind? {
        switch self {
        case .mistral: .mistral
        case .google: .google
        case .local: .local
        case .elevenlabs, .mac: nil
        }
    }
}

/// One line to speak. These fields, with the provider, are what a cached clip depends on (R7).
public struct SpeechRequest: Sendable, Equatable {
    public var model: String
    /// The provider's voice id; empty lets a local server use its own.
    public var voice: String
    public var text: String
    public var cues: [ReadingCue]
    /// ISO 639-1, when the script's language is known.
    public var language: String?

    public init(model: String, voice: String, text: String, cues: [ReadingCue] = [], language: String? = nil) {
        self.model = model
        self.voice = voice
        self.text = text
        self.cues = cues
        self.language = language
    }
}

public struct SpeechVoice: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var detail: String
    /// A language tag as the provider writes it ("fr", "fr_fr", "fr-FR"); nil when it does not say.
    public var language: String?

    public init(id: String, name: String, detail: String = "", language: String? = nil) {
        self.id = id
        self.name = name
        self.detail = detail
        self.language = language
    }
}

public struct SpeechError: Error, Equatable, Sendable {
    public enum Code: String, Sendable, CaseIterable {
        case noKey, noModel, keyRefused, noCredit, busy, unreachable, textRefused, badAnswer, voiceUnavailable
    }
    public var code: Code
    /// The provider's own words, cut and with the key removed; often empty.
    public var detail: String
    public init(_ code: Code, _ detail: String = "") {
        self.code = code
        self.detail = detail
    }
    /// The key of the message in the string catalog; its argument is the provider's name.
    public var messageKey: String { "speech.error." + code.rawValue }
}

/// Speaks, lists voices and checks a key. Every call is one the author asked for (`command`, R1).
public struct SpeechClient: Sendable {
    private let transport: any AiTransport
    private let timeout: Duration
    static let maxBytes = 48 * 1024 * 1024
    static let maxPages = 20

    public init(transport: any AiTransport, timeout: Duration = .seconds(90)) {
        self.transport = transport
        self.timeout = timeout
    }

    /// The clip's bytes (WAV or MP3). `localAddress` is read for the local server only.
    public func speak(
        _ request: SpeechRequest, provider: SpeechProvider, localAddress: String, key: String, command: String = "speech.speak"
    ) async throws -> Data {
        let adapter = try adapter(provider, localAddress: localAddress, model: request.model, key: key)
        let body = try await exchange(adapter.speakPlan(request, key: key), key: key, command: command)
        let audio = try adapter.audio(body)
        if audio.isEmpty { throw SpeechError(.badAnswer) }
        return audio
    }

    /// Every voice the account or the server offers. `model` is needed by a local server only.
    public func voices(
        provider: SpeechProvider, model: String, localAddress: String, key: String, command: String = "speech.voices"
    ) async throws -> [SpeechVoice] {
        let adapter = try adapter(provider, localAddress: localAddress, model: model, key: key)
        var all: [SpeechVoice] = []
        var seen = Set<String>()
        var token: String?
        for _ in 0..<Self.maxPages {
            let page = try await page(adapter, token: token, key: key, command: command)
            all += page.voices.filter { seen.insert($0.id).inserted }
            guard let next = page.next, !next.isEmpty, next != token else { break }
            token = next
        }
        return all
    }

    /// Costs nothing: one page of the voice list.
    public func checkKey(
        provider: SpeechProvider, model: String, localAddress: String, key: String, command: String = "speech.testKey"
    ) async throws {
        _ = try await page(try adapter(provider, localAddress: localAddress, model: model, key: key), token: nil, key: key, command: command)
    }

    private func page(_ adapter: any SpeechAdapter, token: String?, key: String, command: String) async throws -> (voices: [SpeechVoice], next: String?) {
        let body = try await exchange(adapter.voicesPlan(token: token, key: key), key: key, command: command)
        guard let json = (try? JSONValue.parse(String(decoding: body, as: UTF8.self)))?.objectValue else { throw SpeechError(.badAnswer) }
        return try adapter.voices(json)
    }

    private func adapter(_ provider: SpeechProvider, localAddress: String, model: String, key: String) throws -> any SpeechAdapter {
        if provider.keyRequired && key.isEmpty { throw SpeechError(.noKey) }
        switch provider {
        case .mistral: return MistralSpeech()
        case .elevenlabs: return ElevenLabsSpeech()
        case .google: return GeminiSpeech()
        case .local:
            if model.isEmpty { throw SpeechError(.noModel) }
            guard aiEndpointOrigin(localAddress) != nil else { throw SpeechError(.unreachable) }
            return LocalSpeech(address: localAddress.trimmingCharacters(in: .whitespacesAndNewlines), model: model)
        case .mac: throw SpeechError(.voiceUnavailable)
        }
    }

    private func exchange(_ plan: RequestPlan, key: String, command: String) async throws -> Data {
        let transport = transport
        let timeout = timeout
        do {
            return try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    let response = try await transport.send(plan, command: command)
                    var data = Data()
                    for try await chunk in response.body {
                        data.append(chunk)
                        if data.count > Self.maxBytes { throw SpeechError(.badAnswer) }
                    }
                    // A cancelled stream ends quietly: a truncated clip is never returned.
                    try Task.checkCancellation()
                    if !(200..<300).contains(response.status) { throw speechError(status: response.status, body: data, key: key) }
                    return data
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw SpeechError(.unreachable)
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        } catch let error as SpeechError {
            throw error
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw SpeechError(.unreachable)
        }
    }
}

/// HTTP status (and the provider's error code) to what the author is told.
func speechError(status: Int, body: Data, key: String) -> SpeechError {
    var text = String(decoding: body.prefix(20_000), as: UTF8.self)
    if !key.isEmpty { text = text.replacingOccurrences(of: key, with: "•••") }
    let lower = text.lowercased()
    let json = (try? JSONValue.parse(text))?.objectValue
    let nested = json?["detail"]?.objectValue ?? json?["error"]?.objectValue
    let words =
        nested?["message"]?.stringValue ?? json?["message"]?.stringValue ?? json?["detail"]?.stringValue ?? ""
    let detail = String(words.prefix(300))
    let code: SpeechError.Code =
        if status == 402 || lower.contains("insufficient_credits") || lower.contains("quota_exceeded") {
            .noCredit
        } else if status == 401 || status == 403 || lower.contains("api_key_invalid") || lower.contains("api key not valid") {
            .keyRefused
        } else if status == 429 || status >= 500 {
            .busy
        } else if status == 400 || status == 404 || status == 413 || status == 422 {
            .textRefused
        } else {
            // A redirect (refused by the transport) or anything else that is not the API.
            .unreachable
        }
    return SpeechError(code, detail)
}
