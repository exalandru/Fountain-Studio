import FountainCore
import Foundation
import Testing

@testable import FountainAI

// `assistant.config` (several profiles, key account = profile id) to `ai.config` (one profile per provider, key
// account `helpers.<provider>`). The old blob and items are never changed, and a key only reaches a profile that
// has the origin it was stored for.

@Suite struct MigrationTests {
    private final class Keychain: KeyStore, @unchecked Sendable {
        private let lock = NSLock()
        var items: [String: String] = [:]
        var refuseReads = false
        var refuseWrites = false
        private(set) var writes: [String] = []
        private(set) var deletes: [String] = []
        init(_ items: [String: String]) { self.items = items }
        func read(account: String) throws -> String? {
            lock.lock(); defer { lock.unlock() }
            if refuseReads { throw KeychainError(status: -25293) }
            return items[account]
        }
        func write(_ key: String, account: String) throws {
            lock.lock(); defer { lock.unlock() }
            if refuseWrites { throw KeychainError(status: -25293) }
            writes.append(account)
            items[account] = key
        }
        func delete(account: String) throws {
            lock.lock(); defer { lock.unlock() }
            deletes.append(account)
            items[account] = nil
        }
    }

    private struct Rig {
        let suite = testSuite("io.fountainstudio.tests.migration")
        let defaults: UserDefaults
        let store: AiProfileStore
        let blob: String

        init(_ blob: String) {
            defaults = UserDefaults(suiteName: suite)!
            store = AiProfileStore(defaults: defaults)
            self.blob = blob
            defaults.set(blob, forKey: "assistant.config")
        }

        var written: String? { defaults.string(forKey: "ai.config") }
        var untouched: Bool { defaults.string(forKey: "assistant.config") == blob }
        func finish() { defaults.removePersistentDomain(forName: suite) }
    }

    private static func blob(_ active: String, _ profiles: [ConnectionProfile]) -> String {
        compactJSON(AiConfig(activeProfileId: active, profiles: profiles).toJSON())
    }

    @Test func theDefaultProfileKeepsItsKey() {
        let rig = Rig(Self.blob("default", [.standard]))
        defer { rig.finish() }
        let chain = Keychain(["default": "K-DEFAULT"])
        let keys = AiKeys(store: chain)
        rig.store.migrate(keys: keys)
        let config = rig.store.load()
        #expect(config.activeProfileId == "openai" && config.profiles.map(\.id) == ["openai"])
        #expect(config.active.model == "gpt-5" && config.active.baseUrl == "https://api.openai.com")
        #expect(keys.key(for: "openai") == "K-DEFAULT")
        #expect(chain.items == ["default": "K-DEFAULT", "helpers.openai": "K-DEFAULT"])
        #expect(chain.deletes.isEmpty && rig.untouched)
    }

    @Test func severalProfilesKeepTheActiveOneElseTheFirstOfEachProvider() {
        var a1 = ConnectionProfile.preset(.anthropic, id: "a1", name: "Work")
        a1.model = "first"
        var a2 = ConnectionProfile.preset(.anthropic, id: "a2", name: "Home")
        a2.model = "second"
        var m1 = ConnectionProfile.preset(.mistral, id: "m1", name: "M1")
        m1.model = "kept"
        let m2 = ConnectionProfile.preset(.mistral, id: "m2", name: "M2")
        // An old profile whose id is a provider's name: its item must survive and reach no other provider.
        let o = ConnectionProfile.preset(.ollama, id: "local", name: "Local")
        let rig = Rig(Self.blob("a2", [a1, a2, m1, m2, o]))
        defer { rig.finish() }
        let chain = Keychain(["a1": "K-A1", "a2": "K-A2", "m1": "K-M1", "m2": "K-M2", "local": "K-OLLAMA"])
        let keys = AiKeys(store: chain)
        rig.store.migrate(keys: keys)
        var config = rig.store.load()
        #expect(config.activeProfileId == "anthropic" && config.profiles.map(\.id) == ["anthropic", "mistral", "ollama"])
        #expect(config.active.model == "second")
        #expect(config.profile(for: .mistral).model == "kept")
        #expect(keys.key(for: "anthropic") == "K-A2" && keys.key(for: "mistral") == "K-M1" && keys.key(for: "ollama", at: o.baseUrl) == "K-OLLAMA")
        // Switching to the local server afterwards does not pick up the old item named "local".
        config.activate(.local)
        rig.store.apply(config, keys: keys)
        #expect(keys.key(for: "local", at: config.profile(for: .local).baseUrl) == nil)
        for (account, key) in ["a1": "K-A1", "a2": "K-A2", "m1": "K-M1", "m2": "K-M2", "local": "K-OLLAMA"] {
            #expect(chain.items[account] == key)
        }
        #expect(chain.deletes.allSatisfy { $0.hasPrefix("helpers.") } && rig.untouched)
    }

    @Test func aSelfHostedOpenAIBecomesTheLocalServerAndKeepsItsOrigin() {
        var hosted = ConnectionProfile.preset(.openai, id: "mine", name: "Mine")
        hosted.baseUrl = "http://192.168.1.5:8000/v1"
        hosted.model = "qwen3"
        let official = ConnectionProfile.preset(.openai, id: "cloud", name: "Cloud")
        let rig = Rig(Self.blob("mine", [official, hosted]))
        defer { rig.finish() }
        let chain = Keychain(["mine": "K-MINE", "cloud": "K-CLOUD"])
        let keys = AiKeys(store: chain)
        rig.store.migrate(keys: keys)
        let config = rig.store.load()
        #expect(config.activeProfileId == "local" && config.active.provider == .local)
        #expect(config.active.baseUrl == "http://192.168.1.5:8000/v1" && config.active.model == "qwen3")
        #expect(config.profile(for: .openai).baseUrl == "https://api.openai.com")
        #expect(keys.key(for: "local", at: hosted.baseUrl) == "K-MINE" && keys.key(for: "openai") == "K-CLOUD")
        #expect(chain.items["mine"] == "K-MINE" && chain.items["cloud"] == "K-CLOUD")
    }

    @Test func theElectronBlobMigrates() {
        let electron = """
            {"version":1,"activeProfileId":"local","profiles":[{"id":"default","name":"OpenAI","provider":"openai","baseUrl":"https://api.openai.com","model":"gpt-5","timeoutMs":600000,"maxTokens":8192,"reasoningEnabled":false,"reasoningEffort":"auto"},{"id":"local","name":"Local","baseUrl":"http://localhost:8080","model":"qwen3","timeoutMs":300000,"maxTokens":4096}]}
            """
        let rig = Rig(electron)
        defer { rig.finish() }
        let keys = AiKeys(store: Keychain(["local": "K-L"]))
        rig.store.migrate(keys: keys)
        let config = rig.store.load()
        #expect(config.activeProfileId == "local" && config.profiles.map(\.id) == ["openai", "local"])
        #expect(config.active.provider == .local && config.active.baseUrl == "http://localhost:8080")
        #expect(config.active.maxTokens == 4096 && config.active.timeoutMs == 300_000)
        #expect(keys.key(for: "local", at: "http://localhost:8080") == "K-L" && keys.key(for: "openai") == nil)
        #expect(rig.untouched)
    }

    @Test func runningItTwiceGivesTheSameResultAndNeverRestoresARemovedKey() {
        let rig = Rig(Self.blob("default", [.standard]))
        defer { rig.finish() }
        let chain = Keychain(["default": "K"])
        let keys = AiKeys(store: chain)
        rig.store.migrate(keys: keys)
        let first = (rig.written, chain.items, chain.writes)
        rig.store.migrate(keys: AiKeys(store: chain))
        #expect(rig.written == first.0 && chain.items == first.1 && chain.writes == first.2)
        rig.store.apply(rig.store.load(), keyUpdates: [AiKeyUpdate(profileId: "openai", key: nil)], keys: keys)
        rig.store.migrate(keys: AiKeys(store: chain))
        #expect(AiKeys(store: chain).key(for: "openai") == nil && chain.items["default"] == "K")
    }

    @Test(arguments: [true, false])
    func aKeyTheKeychainRefusesIsCopiedAtALaterLaunch(refusesReads: Bool) {
        let rig = Rig(Self.blob("default", [.standard]))
        defer { rig.finish() }
        let chain = Keychain(["default": "K"])
        chain.refuseReads = refusesReads
        chain.refuseWrites = !refusesReads
        let keys = AiKeys(store: chain)
        rig.store.migrate(keys: keys)
        rig.store.migrate(keys: keys)
        #expect(chain.items == ["default": "K"])
        // Refused writes: the key still works for the session.
        #expect(keys.key(for: "openai") == (refusesReads ? nil : "K"))
        chain.refuseReads = false
        chain.refuseWrites = false
        let next = AiKeys(store: chain)
        rig.store.migrate(keys: next)
        #expect(next.key(for: "openai") == "K")
    }

    @Test func aPendingKeyDoesNotFollowAProfileMovedToAnotherOrigin() {
        let rig = Rig(Self.blob("default", [.standard]))
        defer { rig.finish() }
        let chain = Keychain(["default": "K"])
        chain.refuseReads = true
        let keys = AiKeys(store: chain)
        rig.store.migrate(keys: keys)
        var config = rig.store.load()
        config.profiles[0].baseUrl = "https://proxy.example"
        rig.store.apply(config, keys: keys)
        chain.refuseReads = false
        rig.store.migrate(keys: keys)
        #expect(keys.key(for: "openai") == nil && chain.items == ["default": "K"])
    }

    @Test func nothingIsWrittenWithoutAnEarlierConfiguration() {
        let suite = testSuite("io.fountainstudio.tests.migration")
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let chain = Keychain([:])
        let store = AiProfileStore(defaults: defaults)
        store.migrate(keys: AiKeys(store: chain))
        #expect(defaults.string(forKey: "ai.config") == nil && chain.writes.isEmpty)
        #expect(store.load().activeProfileId == "openai")
    }

    @Test func switchingProviderKeepsEachOnesAddressModelAndKey() {
        let rig = Rig(Self.blob("default", [.standard]))
        defer { rig.finish() }
        let chain = Keychain([:])
        let keys = AiKeys(store: chain)
        var config = rig.store.load()
        config.profiles[0].model = "gpt-x"
        rig.store.apply(config, keyUpdates: [AiKeyUpdate(profileId: "openai", key: "K-O")], keys: keys)
        config = rig.store.load()
        config.activate(.local)
        rig.store.apply(config, keys: keys)
        config = rig.store.load()
        #expect(config.active.id == "local" && config.active.baseUrl == "http://localhost:8080")
        #expect(keys.key(for: "local", at: config.active.baseUrl) == nil)
        config.activate(.openai)
        rig.store.apply(config, keys: keys)
        #expect(rig.store.load().active.model == "gpt-x" && keys.key(for: "openai") == "K-O")
    }

    @Test func theReasoningControlCoversBothStoredFields() {
        var p = ConnectionProfile.standard
        #expect(p.reasoning == .off)
        for choice in ReasoningChoice.allCases {
            p.reasoning = choice
            #expect(p.reasoning == choice && p.reasoningEnabled == (choice != .off))
        }
        p.reasoning = .off
        #expect(p.reasoningEffort == .high)
    }

    @Test func theLocalServerSpeaksTheOpenAIWireAndNeedsNoKey() {
        var p = ConnectionProfile.standard
        p.baseUrl = "http://localhost:8080"
        let request = ChatRequest(requestId: "r", mode: .factual, systemPrompt: "S", messages: [ChatMessage(.user, "Q")])
        for key in ["", "K"] {
            #expect(
                providerAdapter(.local).chatRequest(p, apiKey: key, request, .all)
                    == providerAdapter(.openai).chatRequest(p, apiKey: key, request, .all))
        }
        #expect(!providerAdapter(.local).apiKeyRequired && !ProviderPresets.preset(.local).apiKeyRequired)
    }
}
