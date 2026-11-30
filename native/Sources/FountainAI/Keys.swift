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

/// Generic-password items: `service` names the app, `account` the profile id.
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
public final class AiKeys: @unchecked Sendable {
    private let store: any KeyStore
    private let session = MemoryKeyStore()
    private let lock = NSLock()
    private var sessionAccounts: Set<String> = []

    public init(store: any KeyStore) { self.store = store }

    public func key(for profileId: String) -> String? {
        if let k = try? session.read(account: profileId) { return k }
        return (try? store.read(account: profileId)) ?? nil
    }

    public func hasKey(for profileId: String) -> Bool { !(key(for: profileId) ?? "").isEmpty }

    /// True when the key lives in memory only.
    public func sessionOnly(_ profileId: String) -> Bool { lock.lock(); defer { lock.unlock() }; return sessionAccounts.contains(profileId) }

    /// Stores `key` (an empty string removes it). Returns false when only memory could hold it.
    @discardableResult
    public func set(_ key: String, for profileId: String) -> Bool {
        lock.lock(); sessionAccounts.remove(profileId); lock.unlock()
        try? session.delete(account: profileId)
        if key.isEmpty { try? store.delete(account: profileId); return true }
        do {
            try store.write(key, account: profileId)
            return true
        } catch {
            try? session.write(key, account: profileId)
            lock.lock(); sessionAccounts.insert(profileId); lock.unlock()
            return false
        }
    }

    public func remove(_ profileId: String) { set("", for: profileId) }
}

/// The profiles, in UserDefaults as JSON text (`ai.config`): the shape of the Electron `ai-settings.json`.
public struct AiProfileStore: @unchecked Sendable {
    public static let defaultsKey = "assistant.config"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> AiConfig {
        guard let text = defaults.string(forKey: Self.defaultsKey) else { return .standard }
        return AiConfig.sanitize(try? JSONValue.parse(text))
    }

    public func save(_ config: AiConfig) {
        let clean = AiConfig.sanitize(config.toJSON())
        defaults.set(compactJSON(clean.toJSON()), forKey: Self.defaultsKey)
    }
}
