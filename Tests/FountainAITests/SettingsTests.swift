import FountainCore
import Foundation
import Testing

@testable import FountainAI

// The rules of saving the assistant's settings (src/main/ai/settings.ts `saveAiConfig`): keys leave with their
// profile, and a key never silently follows a profile to another network origin (M4).

@Suite struct SettingsTests {
    private func store() -> (AiProfileStore, AiKeys, () -> Void) {
        let suite = testSuite("io.fountainstudio.tests.settings")
        let defaults = UserDefaults(suiteName: suite)!
        return (AiProfileStore(defaults: defaults), AiKeys(store: MemoryKeyStore()), { defaults.removePersistentDomain(forName: suite) })
    }

    @Test func aKeyUpdateIsStoredAndNeverReachesTheProfileJSON() {
        let (profiles, keys, cleanup) = store()
        defer { cleanup() }
        let config = AiConfig.standard
        profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: "openai", key: "TEST-KEY-NOT-REAL")], keys: keys)
        #expect(keys.key(for: "openai") == "TEST-KEY-NOT-REAL")
        #expect(!compactJSON(profiles.load().toJSON()).contains("TEST-KEY"))
        profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: "openai", key: nil)], keys: keys)
        #expect(keys.key(for: "openai") == nil)
    }

    @Test func aPathOnlyChangeKeepsTheKeyAndANewHostClearsIt() {
        let (profiles, keys, cleanup) = store()
        defer { cleanup() }
        var config = AiConfig.standard
        profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: "openai", key: "K1")], keys: keys)
        config.profiles[0].baseUrl = "https://api.openai.com/v1"
        profiles.apply(config, keys: keys)
        #expect(keys.key(for: "openai") == "K1")
        config.profiles[0].baseUrl = "https://other.example"
        profiles.apply(config, keys: keys)
        #expect(keys.key(for: "openai") == nil)
        // A fresh key in the same save is kept.
        profiles.apply(AiConfig.standard, keyUpdates: [AiKeyUpdate(profileId: "openai", key: "K2")], keys: keys)
        config.profiles[0].baseUrl = "http://localhost:8000"
        profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: "openai", key: "K3")], keys: keys)
        #expect(keys.key(for: "openai") == "K3")
        // Another port is another origin.
        config.profiles[0].baseUrl = "http://localhost:8001"
        profiles.apply(config, keys: keys)
        #expect(keys.key(for: "openai") == nil)
    }

    @Test func deletingAProfileDeletesItsKey() {
        let (profiles, keys, cleanup) = store()
        defer { cleanup() }
        var config = AiConfig.standard
        config.profiles.append(.preset(.ollama, id: "ollama", name: "Ollama"))
        profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: "ollama", key: "KL")], keys: keys)
        #expect(keys.key(for: "ollama", at: "http://localhost:11434") == "KL")
        config.profiles.removeAll { $0.id == "ollama" }
        profiles.apply(config, keys: keys)
        #expect(keys.key(for: "ollama", at: "http://localhost:11434") == nil)
        // A key for a profile that does not exist is ignored.
        profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: "ghost", key: "KG")], keys: keys)
        #expect(keys.key(for: "ghost") == nil)
    }

    @Test func whatIsStoredIsAlwaysAValidConfiguration() {
        let (profiles, keys, cleanup) = store()
        defer { cleanup() }
        var config = AiConfig.standard
        config.profiles[0].baseUrl = "javascript:alert(1)"
        config.profiles[0].timeoutMs = 5
        config.profiles[0].maxTokens = 10
        let stored = profiles.apply(config, keys: keys)
        #expect(stored.profiles[0].baseUrl == "https://api.openai.com")
        #expect(stored.profiles[0].timeoutMs == aiTimeoutMsMin && stored.profiles[0].maxTokens == 64)
        #expect(profiles.load() == stored)
    }
}
