import FountainAI
import FountainCore
import Foundation

/// What reading aloud needs from outside, shared by every window: the provider client, the settings, the keys, the
/// clip cache, the Mac voices and the loudspeaker. Tests and captures replace it.
@MainActor
final class SpeechService {
    var client: SpeechClient
    var store: SpeechSettingsStore
    var cache: ReadAloudCache
    /// The Helpers' keys and profiles (a speech request may share them). Looked up only when a key is needed.
    var keys: () -> AiKeys = { AiRuntime.service.keys }
    var helpers: () -> AiConfig = { AiRuntime.service.profiles.load() }
    var makeOutput: () -> any SpeechOutput = { EngineSpeechOutput() }
    var macVoices: () -> [SpeechVoice] = { MacVoices.voices() }
    var renderMac: @Sendable (String, String, [ReadingCue]) async throws -> Data = { try await MacVoices.render($0, voice: $1, cues: $2) }
    /// Capture only (`--capture-reading-log=`): one line per unit played.
    var log: URL?
    /// Voice lists received this session, by provider, model and address.
    private var listed: [String: [SpeechVoice]] = [:]
    private var mac: [SpeechVoice]?

    init(client: SpeechClient, store: SpeechSettingsStore, cache: ReadAloudCache) {
        self.client = client
        self.store = store
        self.cache = cache
    }

    func key(_ settings: SpeechSettings, provider: SpeechProvider? = nil) -> (key: String, shared: Bool)? {
        let provider = provider ?? settings.provider
        return store.key(for: provider, settings: settings, helpers: helpers(), keys: keys())
    }

    private func listName(_ settings: SpeechSettings) -> String {
        let p = settings.provider
        return p == .local ? "local|\(settings.model(for: p))|\(settings.localAddress)" : p.rawValue
    }

    /// The voices already known, without asking anyone (R1). Nil: not listed yet.
    func knownVoices(_ settings: SpeechSettings) -> [SpeechVoice]? {
        if settings.provider == .mac {
            if mac == nil { mac = macVoices() }
            return mac
        }
        return listed[listName(settings)]
    }

    /// Asked for by the author (Play, the voices sheet). Kept for the session.
    func voices(_ settings: SpeechSettings) async throws -> [SpeechVoice] {
        if let known = knownVoices(settings) { return known }
        let provider = settings.provider
        let name = listName(settings)
        do {
            let voices = try await client.voices(
                provider: provider, model: settings.model(for: provider), localAddress: settings.localAddress, key: key(settings)?.key ?? "")
            // An account with no voice yet may get one: an empty list of an online provider is asked for again.
            if !voices.isEmpty || provider == .local { listed[name] = voices }
            return voices
        } catch let error as SpeechError where provider == .local && (error.code == .textRefused || error.code == .badAnswer) {
            // A server without a voice list speaks with its own voice.
            listed[name] = []
            return []
        }
    }

    /// A key or an address changed: what was listed with the old one is forgotten.
    func forgetVoices() { listed = [:] }
}
