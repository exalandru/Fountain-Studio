import FountainCore
import Foundation

/// A change to the key of one profile: nil or empty removes it.
public struct AiKeyUpdate: Sendable, Equatable {
    public var profileId: String
    public var key: String?
    public init(profileId: String, key: String?) {
        self.profileId = profileId
        self.key = key
    }
}

extension AiProfileStore {
    /// `saveAiConfig`: stores the sanitised profiles and applies the key updates.
    ///  - the key of a profile that no longer exists is removed;
    ///  - M4: a stored key must not silently follow a profile to a new network origin. A path-only change keeps it;
    ///    a scheme / host / port change clears it unless the same save brings a fresh non-empty key.
    /// Returns the configuration as stored.
    @discardableResult
    public func apply(_ requested: AiConfig, keyUpdates: [AiKeyUpdate] = [], keys: AiKeys) -> AiConfig {
        let previous = load()
        let config = AiConfig.sanitize(requested.onePerProvider().toJSON()).onePerProvider()
        let ids = Set(config.profiles.map(\.id))
        for old in previous.profiles where !ids.contains(old.id) { keys.remove(old.id, at: old.baseUrl) }
        let updates = Dictionary(keyUpdates.map { ($0.profileId, $0) }, uniquingKeysWith: { _, last in last })
        for profile in config.profiles {
            guard let prior = previous.profiles.first(where: { $0.id == profile.id }), keys.hasKey(for: profile.id, at: prior.baseUrl)
            else { continue }
            if sameAiEndpointOrigin(prior.baseUrl, profile.baseUrl) { continue }
            // A fresh key replaces the old one, except where each origin has its own account.
            if !AiKeys.isAddressBound(profile.id), let key = updates[profile.id]?.key, !key.isEmpty { continue }
            keys.remove(profile.id, at: prior.baseUrl)
        }
        for update in keyUpdates {
            guard let profile = config.profiles.first(where: { $0.id == update.profileId }) else { continue }
            keys.set(update.key ?? "", for: profile.id, at: profile.baseUrl)
            keyCopyDone(profile.id)
            keyBindingDone(profile.id, keys: keys)
        }
        save(config)
        return config
    }
}

/// How OpenAI is paid: the ChatGPT plan, an API key, or nothing chosen yet.
public enum OpenAIAccess: String, Sendable { case plan, key, none }

// The ChatGPT plan's choices, in UserDefaults: no token, no address, no key.
extension AiProfileStore {
    public var openAIAccess: OpenAIAccess? {
        get { defaults.string(forKey: "ai.openai.access").flatMap(OpenAIAccess.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: "ai.openai.access") }
    }

    /// The model chosen for the plan (the key's model stays in the profile).
    public var planModel: String? {
        get { defaults.string(forKey: "ai.openai.planModel") }
        nonmutating set { defaults.set(newValue, forKey: "ai.openai.planModel") }
    }

    /// The account's models as last listed.
    public var planModels: [ChatGPTModel] {
        defaults.data(forKey: "ai.openai.planModels").flatMap { try? JSONDecoder().decode([ChatGPTModel].self, from: $0) } ?? []
    }

    public func setPlanModels(_ models: [ChatGPTModel]) {
        defaults.set(try? JSONEncoder().encode(models), forKey: "ai.openai.planModels")
    }

    /// The « you are using your plan » message was shown.
    public var planWelcomeShown: Bool {
        get { defaults.bool(forKey: "ai.chatgpt.welcomeShown") }
        nonmutating set { defaults.set(newValue, forKey: "ai.chatgpt.welcomeShown") }
    }
}
