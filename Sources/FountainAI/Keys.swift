import FountainCore
import Foundation
import Security

// Where the assistant's settings live: profiles in UserDefaults (D7, same JSON shape as the Electron
// `ai-settings.json`), keys in the Keychain only. A key is never written to UserDefaults, a file or a log.

public protocol KeyStore: Sendable {
    func read(account: String) throws -> String?
    func write(_ key: String, account: String) throws
    func delete(account: String) throws
}

public struct KeychainError: Error, Equatable, Sendable {
    public var status: Int32
    /// `SecCopyErrorMessageString`, never the key.
    public var message: String { (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)" }
}

/// Generic-password items: `service` names the app, `account` is chosen by `AiKeys`.
public struct KeychainKeyStore: KeyStore {
    public let service: String

    public init(service: String = "io.fountainstudio.assistant") { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func read(account: String) throws -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ key: String, account: String) throws {
        let data = Data(key.utf8)
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var add = query(account)
        add[kSecValueData as String] = data
        // Readable only while the Mac is unlocked, never migrated to another device.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Keys held for the session only (tests, and the fallback when the Keychain refuses).
public final class MemoryKeyStore: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: String] = [:]
    public init() {}
    public func read(account: String) throws -> String? { lock.lock(); defer { lock.unlock() }; return keys[account] }
    public func write(_ key: String, account: String) throws { lock.lock(); keys[account] = key; lock.unlock() }
    public func delete(account: String) throws { lock.lock(); keys[account] = nil; lock.unlock() }
}

/// The keys of the profiles: the Keychain first; when it refuses a write the key is kept in memory for the session
/// and `sessionOnly` says so (the interface tells the author).
///
/// The account of a profile is `helpers.<id>`. For a server whose address the author chooses (`isAddressBound`) the
/// origin is part of it (`helpers.<id>|<origin>`, `speech.local|<origin>`): such a key cannot be found for another
/// address, whatever the Keychain refused. The builds that stored `assistant.config` used the bare profile id: those
/// items are only ever READ (by the migration). A profile id holds no dot (`sanitize`), so the two never meet.
public final class AiKeys: @unchecked Sendable {
    private let store: any KeyStore
    private let session = MemoryKeyStore()
    private let lock = NSLock()
    private var sessionAccounts: Set<String> = []

    public init(store: any KeyStore) { self.store = store }

    /// The profiles and the speech provider whose server the author chooses.
    public static func isAddressBound(_ id: String) -> Bool { id == ProviderKind.local.rawValue || id == ProviderKind.ollama.rawValue }

    /// Nil: an address-bound key without an address it could belong to.
    public static func account(for profileId: String, at address: String = "") -> String? { bound("helpers.", profileId, address) }
    /// The account of the key entered for speech alone.
    public static func speechAccount(for provider: String, at address: String = "") -> String? { bound("speech.", provider, address) }

    private static func bound(_ prefix: String, _ id: String, _ address: String) -> String? {
        guard isAddressBound(id) else { return prefix + id }
        return aiEndpointOrigin(address).map { prefix + id + "|" + $0 }
    }

    /// `at`: the address the key would be sent to; only read for an address-bound profile.
    public func key(for profileId: String, at address: String = "") -> String? { value(Self.account(for: profileId, at: address)) }

    public func speechKey(for provider: String, at address: String = "") -> String? { value(Self.speechAccount(for: provider, at: address)) }

    public func hasKey(for profileId: String, at address: String = "") -> Bool { !(key(for: profileId, at: address) ?? "").isEmpty }

    /// True when the key lives in memory only.
    public func sessionOnly(_ profileId: String, at address: String = "") -> Bool {
        guard let account = Self.account(for: profileId, at: address) else { return false }
        lock.lock(); defer { lock.unlock() }; return sessionAccounts.contains(account)
    }

    /// Stores `key` (an empty string removes it). Returns false when only memory could hold it.
    @discardableResult
    public func set(_ key: String, for profileId: String, at address: String = "") -> Bool {
        put(key, Self.account(for: profileId, at: address))
    }

    @discardableResult
    public func setSpeechKey(_ key: String, for provider: String, at address: String = "") -> Bool {
        put(key, Self.speechAccount(for: provider, at: address))
    }

    public func remove(_ profileId: String, at address: String = "") { set("", for: profileId, at: address) }

    // Address-bound keys stored before the origin was part of the account (`helpers.local`, `speech.local`). They are
    // only used for the origin recorded for them: `AiProfileStore.bindKeys`, `SpeechSettings.localKeyOrigin`.

    func unboundKey(_ profileId: String) throws -> String? { try store.read(account: "helpers." + profileId) }
    func removeUnboundKey(_ profileId: String) { try? store.delete(account: "helpers." + profileId) }
    func unboundSpeechKey(_ provider: String) -> String? { (try? store.read(account: "speech." + provider)) ?? nil }
    func removeUnboundSpeechKey(_ provider: String) { try? store.delete(account: "speech." + provider) }

    private func value(_ account: String?) -> String? {
        guard let account else { return nil }
        if let k = try? session.read(account: account) { return k }
        return (try? store.read(account: account)) ?? nil
    }

    private func put(_ key: String, _ account: String?) -> Bool {
        guard let account else { return key.isEmpty }
        lock.lock(); sessionAccounts.remove(account); lock.unlock()
        try? session.delete(account: account)
        if key.isEmpty { try? store.delete(account: account); return true }
        do {
            try store.write(key, account: account)
            return true
        } catch {
            try? session.write(key, account: account)
            lock.lock(); sessionAccounts.insert(account); lock.unlock()
            return false
        }
    }

    /// The key an earlier build stored for its profile `id`. Read only; throws when the Keychain refuses.
    func previousKey(_ id: String) throws -> String? { try store.read(account: id) }
}

/// The profiles, in UserDefaults as JSON text (`ai.config`): the shape of the Electron `ai-settings.json`, one
/// profile per provider. Until `ai.config` exists it is computed from `assistant.config`, which is never written.
public struct AiProfileStore: @unchecked Sendable {
    public static let defaultsKey = "ai.config"
    public static let previousDefaultsKey = "assistant.config"
    /// The providers whose key has not been copied to its new account yet.
    static let pendingKeysDefaultsKey = "ai.config.keysToCopy"
    /// Address-bound profiles whose key may still be in its old account, with the origin it belongs to.
    static let unboundKeysDefaultsKey = "ai.config.keysToBind"
    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> AiConfig {
        if let text = defaults.string(forKey: Self.defaultsKey) { return AiConfig.sanitize(try? JSONValue.parse(text)).onePerProvider() }
        return previous()?.config ?? AiConfig.standard.onePerProvider()
    }

    public func save(_ config: AiConfig) {
        let clean = AiConfig.sanitize(config.onePerProvider().toJSON()).onePerProvider()
        defaults.set(compactJSON(clean.toJSON()), forKey: Self.defaultsKey)
    }

    /// Writes `ai.config` from `assistant.config` when it is absent and copies each kept profile's key to its new
    /// account, only to a profile that still has the origin the key was stored for. A copy the Keychain refuses is
    /// tried again at the next launch. Running it again changes nothing. The old blob and items are left as they are.
    public func migrate(keys: AiKeys) {
        bindKeys(keys)
        guard let previous = previous() else { return }
        if defaults.string(forKey: Self.defaultsKey) == nil {
            // The list first: an interruption between the two writes starts the migration over.
            defaults.set(previous.config.profiles.map(\.id), forKey: Self.pendingKeysDefaultsKey)
            save(previous.config)
        }
        let current = load()
        for id in defaults.stringArray(forKey: Self.pendingKeysDefaultsKey) ?? [] {
            guard let source = previous.sources[id], let target = current.profiles.first(where: { $0.id == id }),
                sameAiEndpointOrigin(source.baseUrl, target.baseUrl),
                keys.sessionOnly(id, at: target.baseUrl) || !keys.hasKey(for: id, at: target.baseUrl)
            else { keyCopyDone(id); continue }
            do {
                guard let key = try keys.previousKey(source.id), !key.isEmpty else { keyCopyDone(id); continue }
                if keys.set(key, for: id, at: target.baseUrl) { keyCopyDone(id) }
            } catch {}
        }
    }

    /// Keys stored as `helpers.<id>` for an address-bound profile move to the account of the origin the profile had at
    /// the first launch that looked: recorded once, so that they can never follow a later address. A move the Keychain
    /// refuses is tried again at the next launch.
    private func bindKeys(_ keys: AiKeys) {
        var pending = defaults.dictionary(forKey: Self.unboundKeysDefaultsKey) as? [String: String]
        if pending == nil {
            let bound = load().profiles.filter { AiKeys.isAddressBound($0.id) }
            pending = Dictionary(bound.compactMap { p in aiEndpointOrigin(p.baseUrl).map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
            defaults.set(pending, forKey: Self.unboundKeysDefaultsKey)
        }
        for (id, origin) in pending ?? [:] {
            do {
                if let key = try keys.unboundKey(id), !key.isEmpty {
                    if !keys.hasKey(for: id, at: origin), !keys.set(key, for: id, at: origin) { continue }
                }
                keyBindingDone(id, keys: keys)
            } catch {}
        }
    }

    /// The old account of this profile is not to be read any more (moved, or the author set or removed its key since).
    func keyBindingDone(_ id: String, keys: AiKeys) {
        guard var pending = defaults.dictionary(forKey: Self.unboundKeysDefaultsKey) as? [String: String], pending[id] != nil else { return }
        keys.removeUnboundKey(id)
        pending[id] = nil
        defaults.set(pending, forKey: Self.unboundKeysDefaultsKey)
    }

    /// Nothing is left to copy for this provider (copied, nothing to copy, or the author set its key since).
    func keyCopyDone(_ id: String) {
        guard let pending = defaults.stringArray(forKey: Self.pendingKeysDefaultsKey), pending.contains(id) else { return }
        defaults.set(pending.filter { $0 != id }, forKey: Self.pendingKeysDefaultsKey)
    }

    /// The configuration of `assistant.config` normalised, and for each new profile the old one it comes from.
    /// An `openai` profile that points elsewhere than api.openai.com is a local server.
    private func previous() -> (config: AiConfig, sources: [String: ConnectionProfile])? {
        guard let text = defaults.string(forKey: Self.previousDefaultsKey) else { return nil }
        let old = AiConfig.sanitize(try? JSONValue.parse(text))
        let official = ProviderPresets.preset(.openai).defaultBaseURL
        var moved = old
        for i in moved.profiles.indices where moved.profiles[i].provider == .openai {
            if !sameAiEndpointOrigin(moved.profiles[i].baseUrl, official) { moved.profiles[i].provider = .local }
        }
        var sources: [String: ConnectionProfile] = [:]
        // The same choice as `onePerProvider`: the active profile, else the first of its provider.
        for (index, p) in moved.profiles.enumerated() where p.id == moved.activeProfileId || sources[p.provider.rawValue] == nil {
            sources[p.provider.rawValue] = old.profiles[index]
        }
        return (moved.onePerProvider(), sources)
    }
}
