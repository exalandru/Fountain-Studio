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
        for old in previous.profiles where !ids.contains(old.id) { keys.remove(old.id) }
        let updates = Dictionary(keyUpdates.map { ($0.profileId, $0) }, uniquingKeysWith: { _, last in last })
        for profile in config.profiles {
            guard let prior = previous.profiles.first(where: { $0.id == profile.id }), keys.hasKey(for: profile.id) else { continue }
            if sameAiEndpointOrigin(prior.baseUrl, profile.baseUrl) { continue }
            if let key = updates[profile.id]?.key, !key.isEmpty { continue }
            keys.remove(profile.id)
        }
        for update in keyUpdates where ids.contains(update.profileId) {
            keys.set(update.key ?? "", for: update.profileId)
            keyCopyDone(update.profileId)
        }
        save(config)
        return config
    }
}
