import FountainCore
import Foundation

// Connection profiles (src/shared/ai/index.ts, providers/types.ts, origin.ts). The JSON shape is the one
// the Electron build stored in `ai-settings.json`, so a profile written by either build reads in the other.

public enum ProviderKind: String, Sendable, CaseIterable, Codable {
    case openai, anthropic, google, ollama, mistral
    /// Any OpenAI-compatible server on the author's machine or network: the OpenAI wire, a key only if it asks.
    case local
    /// Profiles written before multi-provider support are OpenAI-compatible.
    public static let `default`: ProviderKind = .openai
}

public struct ProviderPreset: Sendable, Equatable {
    public let kind: ProviderKind
    public let defaultBaseURL: String
    public let defaultModel: String
    public let apiKeyRequired: Bool
    /// The provider's page where a key is created; nil for a server of the author's own.
    public var keyPage: String? = nil
}

public enum ProviderPresets {
    public static func preset(_ kind: ProviderKind) -> ProviderPreset {
        switch kind {
        case .openai:
            ProviderPreset(
                kind: .openai, defaultBaseURL: "https://api.openai.com", defaultModel: "gpt-5", apiKeyRequired: true,
                keyPage: "https://platform.openai.com/api-keys")
        case .anthropic:
            ProviderPreset(
                kind: .anthropic, defaultBaseURL: "https://api.anthropic.com", defaultModel: "claude-opus-5", apiKeyRequired: true,
                keyPage: "https://platform.claude.com/settings/keys")
        case .google:
            ProviderPreset(
                kind: .google, defaultBaseURL: "https://generativelanguage.googleapis.com", defaultModel: "gemini-2.5-pro",
                apiKeyRequired: true, keyPage: "https://aistudio.google.com/apikey")
        case .ollama: ProviderPreset(kind: .ollama, defaultBaseURL: "http://localhost:11434", defaultModel: "llama3.1", apiKeyRequired: false)
        case .mistral:
            ProviderPreset(
                kind: .mistral, defaultBaseURL: "https://api.mistral.ai", defaultModel: "mistral-large-latest", apiKeyRequired: true,
                keyPage: "https://console.mistral.ai/api-keys")
        case .local: ProviderPreset(kind: .local, defaultBaseURL: "http://localhost:8080", defaultModel: "qwen3", apiKeyRequired: false)
        }
    }
}

/// How much hidden reasoning to ask for once reasoning is on. `auto` leaves the graded field out.
public enum ReasoningEffort: String, Sendable, CaseIterable, Codable { case auto, low, medium, high }

public struct ConnectionProfile: Sendable, Equatable, Codable {
    public var id: String
    public var name: String
    public var provider: ProviderKind
    public var baseUrl: String
    public var model: String
    public var timeoutMs: Int
    public var maxTokens: Int
    public var reasoningEnabled: Bool
    public var reasoningEffort: ReasoningEffort

    public init(
        id: String, name: String, provider: ProviderKind, baseUrl: String, model: String, timeoutMs: Int = 600_000,
        maxTokens: Int = 8_192, reasoningEnabled: Bool = false, reasoningEffort: ReasoningEffort = .auto
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.baseUrl = baseUrl
        self.model = model
        self.timeoutMs = timeoutMs
        self.maxTokens = maxTokens
        self.reasoningEnabled = reasoningEnabled
        self.reasoningEffort = reasoningEffort
    }

    /// `DEFAULT_AI_PROFILE`.
    public static let standard = ConnectionProfile(
        id: "default", name: "OpenAI", provider: .openai, baseUrl: "https://api.openai.com", model: "gpt-5")

    /// A profile for `kind` with the preset's endpoint and model.
    public static func preset(_ kind: ProviderKind, id: String, name: String) -> ConnectionProfile {
        let p = ProviderPresets.preset(kind)
        return ConnectionProfile(id: id, name: name, provider: kind, baseUrl: p.defaultBaseURL, model: p.defaultModel)
    }
}

/// The Reasoning control of the settings: one choice over the two stored fields.
public enum ReasoningChoice: String, Sendable, CaseIterable { case off, auto, low, medium, high }

extension ConnectionProfile {
    /// Off keeps the stored depth, so that switching reasoning back on in another build finds it.
    public var reasoning: ReasoningChoice {
        get { reasoningEnabled ? ReasoningChoice(rawValue: reasoningEffort.rawValue) ?? .auto : .off }
        set {
            reasoningEnabled = newValue != .off
            if let effort = ReasoningEffort(rawValue: newValue.rawValue) { reasoningEffort = effort }
        }
    }
}

extension ProviderKind {
    /// The name a profile created for this provider is stored under (the interface shows the localised one).
    var profileName: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .google: "Google Gemini"
        case .mistral: "Mistral"
        case .ollama: "Ollama"
        case .local: "Local server"
        }
    }
}

public let aiTimeoutMsMin = 60_000
public let aiTimeoutMsMax = 1_800_000

public struct AiConfig: Sendable, Equatable {
    public var version = 1
    public var activeProfileId: String
    public var profiles: [ConnectionProfile]

    public static let standard = AiConfig(activeProfileId: "default", profiles: [.standard])

    public init(activeProfileId: String, profiles: [ConnectionProfile]) {
        self.activeProfileId = activeProfileId
        self.profiles = profiles
    }

    public var active: ConnectionProfile { profiles.first { $0.id == activeProfileId } ?? profiles.first ?? .standard }

    /// One profile per provider, its id the provider's name; the active one wins over the others of its
    /// provider, otherwise the first one does. `activeProfileId` is then the provider of the helpers.
    public func onePerProvider() -> AiConfig {
        let current = active
        var kept: [ConnectionProfile] = []
        for p in profiles where !kept.contains(where: { $0.provider == p.provider }) {
            var chosen = p.provider == current.provider ? current : p
            chosen.id = chosen.provider.rawValue
            kept.append(chosen)
        }
        return AiConfig(activeProfileId: current.provider.rawValue, profiles: kept)
    }

    /// The stored profile of `kind`, or a new one with the preset's address and model.
    public func profile(for kind: ProviderKind) -> ConnectionProfile {
        profiles.first { $0.provider == kind } ?? .preset(kind, id: kind.rawValue, name: kind.profileName)
    }

    /// Makes `kind` the helpers' provider; every other provider keeps its address, model and key.
    public mutating func activate(_ kind: ProviderKind) {
        if !profiles.contains(where: { $0.provider == kind }) { profiles.append(profile(for: kind)) }
        activeProfileId = profile(for: kind).id
    }

    /// `sanitizeAiConfig`: whatever was read, the result is a valid configuration (at most 10 profiles).
    public static func sanitize(_ raw: JSONValue?) -> AiConfig {
        guard let input = raw?.objectValue else { return .standard }
        var profiles: [ConnectionProfile] = []
        for (index, candidate) in (input["profiles"]?.arrayValue ?? []).prefix(10).enumerated() {
            guard let p = candidate.objectValue else { continue }
            let id = safeId(p["id"]?.stringValue, fallback: "profile-\(index + 1)")
            if profiles.contains(where: { $0.id == id }) { continue }
            let name = p["name"]?.stringValue.map { jsTrim($0) }.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) } ?? "Profile \(index + 1)"
            let model = p["model"]?.stringValue.map { jsTrim($0) }.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) } ?? ConnectionProfile.standard.model
            profiles.append(
                ConnectionProfile(
                    id: id, name: name,
                    provider: p["provider"]?.stringValue.flatMap(ProviderKind.init(rawValue:)) ?? .default,
                    baseUrl: safeURL(p["baseUrl"]?.stringValue, fallback: ConnectionProfile.standard.baseUrl),
                    model: model,
                    timeoutMs: boundedInteger(p["timeoutMs"], fallback: 600_000, aiTimeoutMsMin, aiTimeoutMsMax),
                    maxTokens: boundedInteger(p["maxTokens"], fallback: 8_192, 64, 200_000),
                    reasoningEnabled: p["reasoningEnabled"]?.boolValue ?? false,
                    reasoningEffort: p["reasoningEffort"]?.stringValue.flatMap(ReasoningEffort.init(rawValue:)) ?? .auto))
        }
        if profiles.isEmpty { profiles.append(.standard) }
        let candidate = safeId(input["activeProfileId"]?.stringValue, fallback: profiles[0].id)
        return AiConfig(activeProfileId: profiles.contains { $0.id == candidate } ? candidate : profiles[0].id, profiles: profiles)
    }

    public func toJSON() -> JSONValue {
        func number(_ n: Int) -> JSONValue { .number(Double(n)) }
        return .object(
            aiMap([
                ("version", number(1)), ("activeProfileId", .string(activeProfileId)),
                (
                    "profiles",
                    .array(
                        profiles.map {
                            .object(
                                aiMap([
                                    ("id", .string($0.id)), ("name", .string($0.name)), ("provider", .string($0.provider.rawValue)),
                                    ("baseUrl", .string($0.baseUrl)), ("model", .string($0.model)), ("timeoutMs", number($0.timeoutMs)),
                                    ("maxTokens", number($0.maxTokens)), ("reasoningEnabled", .bool($0.reasoningEnabled)),
                                    ("reasoningEffort", .string($0.reasoningEffort.rawValue)),
                                ]))
                        })
                ),
            ]))
    }
}

func aiMap(_ pairs: [(String, JSONValue)]) -> OrderedMap<JSONValue> {
    var m = OrderedMap<JSONValue>()
    for (k, v) in pairs { m[k] = v }
    return m
}

private func jsTrim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

private func boundedInteger(_ v: JSONValue?, fallback: Int, _ lo: Int, _ hi: Int) -> Int {
    guard let d = v?.numberValue, d.isFinite else { return fallback }
    // Math.round: halves go up.
    return min(hi, max(lo, Int((d + 0.5).rounded(.down))))
}

private func safeId(_ v: String?, fallback: String) -> String {
    guard let v, (1...80).contains(v.utf16.count),
        v.unicodeScalars.allSatisfy({ ($0.value < 128) && ($0.properties.isAlphabetic || ("0"..."9").contains(Character($0)) || $0 == "_" || $0 == "-") })
    else { return fallback }
    return v
}

private func safeURL(_ v: String?, fallback: String) -> String {
    guard let v, v.utf16.count <= 2_000, let c = URLComponents(string: jsTrim(v)),
        let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = c.host, !host.isEmpty,
        c.user == nil, c.password == nil
    else { return fallback }
    var out = c
    out.scheme = scheme
    out.host = host.lowercased()
    guard var s = out.string else { return fallback }
    while s.hasSuffix("/") { s.removeLast() }
    return s
}

// MARK: Origin (M4): a stored key only goes to the origin it was saved against

/// scheme + host + effective port; nil for anything that is not a plain http(s) endpoint.
public func aiEndpointOrigin(_ url: String) -> String? {
    guard let c = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
        let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
        c.user == nil, c.password == nil, let host = c.host?.lowercased(), !host.isEmpty
    else { return nil }
    return "\(scheme)://\(host):\(c.port ?? (scheme == "https" ? 443 : 80))"
}

public func sameAiEndpointOrigin(_ a: String, _ b: String) -> Bool {
    guard let x = aiEndpointOrigin(a), let y = aiEndpointOrigin(b) else { return false }
    return x == y
}
