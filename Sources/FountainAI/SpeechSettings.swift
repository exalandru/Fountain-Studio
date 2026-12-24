import Foundation

// The speech settings (`speech.config` in UserDefaults, no key in them) and which key a speech request may use (R2).

public struct SpeechSettings: Sendable, Equatable, Codable {
    public var provider: SpeechProvider = .mistral
    /// The chosen model per provider (raw value); absent = the provider's default.
    public var models: [String: String] = [:]
    public var localAddress = "http://localhost:8080"
    public var actParentheticals = true
    /// The first-use question was answered.
    public var firstUseAnswered = false
    /// The origin of the local server's speech key still in its old account, which did not name it
    /// (`speech.local`); set to nil once that key is replaced or removed. Never set to a new origin.
    public var localKeyOrigin: String?
    // The reading bar's options.
    public var dialogueOnly = false
    public var stopAtSceneEnd = false
    public var announceNames = false
    public var speed = 1.0

    public static let speeds: [Double] = [0.8, 1, 1.25, 1.5]

    public init() {}

    public func model(for provider: SpeechProvider) -> String { models[provider.rawValue] ?? provider.models.first ?? "" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? c.decode(SpeechProvider.self, forKey: .provider)) ?? .mistral
        models = (try? c.decode([String: String].self, forKey: .models)) ?? [:]
        if let address = try? c.decode(String.self, forKey: .localAddress), aiEndpointOrigin(address) != nil { localAddress = address }
        actParentheticals = (try? c.decode(Bool.self, forKey: .actParentheticals)) ?? true
        firstUseAnswered = (try? c.decode(Bool.self, forKey: .firstUseAnswered)) ?? false
        localKeyOrigin = try? c.decode(String.self, forKey: .localKeyOrigin)
        dialogueOnly = (try? c.decode(Bool.self, forKey: .dialogueOnly)) ?? false
        stopAtSceneEnd = (try? c.decode(Bool.self, forKey: .stopAtSceneEnd)) ?? false
        announceNames = (try? c.decode(Bool.self, forKey: .announceNames)) ?? false
        if let value = try? c.decode(Double.self, forKey: .speed), Self.speeds.contains(value) { speed = value }
    }
}

public struct SpeechSettingsStore: @unchecked Sendable {
    public static let defaultsKey = "speech.config"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> SpeechSettings {
        guard let text = defaults.string(forKey: Self.defaultsKey),
            let settings = try? JSONDecoder().decode(SpeechSettings.self, from: Data(text.utf8))
        else { return SpeechSettings() }
        return settings
    }

    public func save(_ settings: SpeechSettings) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(settings) else { return }
        defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.defaultsKey)
    }

    /// The key a request to `provider` may carry: its own speech key, else the Helpers key of the same account when
    /// that profile points at the same origin. `shared` says it is the Helpers one. Nil: there is none.
    public func key(for provider: SpeechProvider, settings: SpeechSettings, helpers: AiConfig, keys: AiKeys) -> (key: String, shared: Bool)? {
        guard provider != .mac else { return nil }
        let address = provider.officialAddress ?? settings.localAddress
        if let own = keys.speechKey(for: provider.rawValue, at: address), !own.isEmpty { return (own, false) }
        if provider == .local, let origin = settings.localKeyOrigin, origin == aiEndpointOrigin(address),
            let own = keys.unboundSpeechKey(provider.rawValue), !own.isEmpty
        {
            return (own, false)
        }
        guard let kind = provider.helpersKind, let profile = helpers.profiles.first(where: { $0.provider == kind }),
            sameAiEndpointOrigin(profile.baseUrl, address), let key = keys.key(for: profile.id, at: profile.baseUrl), !key.isEmpty
        else { return nil }
        return (key, true)
    }

    /// Stores (or, empty, removes) the speech key of `provider`, bound to the address in `settings`, and saves them.
    /// Returns false when only memory could hold the key.
    @discardableResult
    public func setKey(_ key: String, for provider: SpeechProvider, settings: inout SpeechSettings, keys: AiKeys) -> Bool {
        guard provider != .mac else { return true }
        if provider == .local, settings.localKeyOrigin == aiEndpointOrigin(settings.localAddress) {
            keys.removeUnboundSpeechKey(provider.rawValue)
            settings.localKeyOrigin = nil
        }
        save(settings)
        return keys.setSpeechKey(key, for: provider.rawValue, at: provider.officialAddress ?? settings.localAddress)
    }
}
