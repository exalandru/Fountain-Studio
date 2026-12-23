import FountainCore
import Foundation
import Testing

@testable import FountainAI

// I7: the only code that sends a request is `URLSessionTransport`, and in tests it sits behind a URLProtocol
// that answers from memory and FAILS any request not marked as coming from an assistant command. No test here
// can reach a network: the session is built with this protocol only.

final class GuardProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable { var url: String; var method: String; var headers: [String: String]; var body: String; var command: String? }
    final class State: @unchecked Sendable {
        let lock = NSLock()
        var seen: [Seen] = []
        var unmarked: [String] = []
        var stopped: [String] = []
        var reply: @Sendable (Seen) -> (Int, [String: String], [Data]) = { _ in (200, [:], []) }
        func reset() { lock.lock(); seen = []; unmarked = []; stopped = []; reply = { _ in (200, [:], []) }; lock.unlock() }
    }
    static let state = State()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        } else if let b = request.httpBody { body = b }
        let command = URLProtocol.property(forKey: aiCommandPropertyKey, in: request) as? String
        let seen = Seen(
            url: request.url?.absoluteString ?? "", method: request.httpMethod ?? "", headers: request.allHTTPHeaderFields ?? [:],
            body: String(decoding: body, as: UTF8.self), command: command)
        Self.state.lock.lock()
        Self.state.seen.append(seen)
        if command == nil { Self.state.unmarked.append(seen.url) }
        let reply = Self.state.reply
        Self.state.lock.unlock()
        // The guard of I7: a request that no assistant command asked for never gets an answer.
        guard command != nil else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        // A request that is never answered: only a cancellation ends it.
        if seen.url.hasSuffix("/slow") { return }
        let (status, headers, chunks) = reply(seen)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for c in chunks { client?.urlProtocol(self, didLoad: c) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.state.lock.lock()
        Self.state.stopped.append(request.url?.absoluteString ?? "")
        Self.state.lock.unlock()
    }
}

@Suite(.serialized) struct TransportTests {
    private func transport() -> URLSessionTransport {
        GuardProtocol.state.reset()
        return URLSessionTransport(protocolClasses: [GuardProtocol.self])
    }

    private func profile() -> ConnectionProfile {
        ConnectionProfile(id: "p", name: "P", provider: .anthropic, baseUrl: "http://stub.invalid", model: "claude-x", timeoutMs: 60_000, maxTokens: 256)
    }

    @Test func aRequestCarriesItsPlanAndItsCommandAndNothingElse() async throws {
        let t = transport()
        GuardProtocol.state.reply = { _ in
            (200, ["Content-Type": "text/event-stream"], [Data("data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}\n\n".utf8)])
        }
        let out = try await AiClient(transport: t).chat(
            profile: profile(), apiKey: "TEST-KEY-NOT-REAL",
            request: ChatRequest(requestId: "r", mode: .factual, systemPrompt: "S", messages: [ChatMessage(.user, "Q")]), command: AiCommand.synonyms)
        #expect(out.text == "Hi")
        let seen = GuardProtocol.state.seen
        #expect(seen.count == 1)
        #expect(seen[0].url == "http://stub.invalid/v1/messages")
        #expect(seen[0].method == "POST")
        #expect(seen[0].command == AiCommand.synonyms)
        #expect(seen[0].headers["x-api-key"] == "TEST-KEY-NOT-REAL")
        #expect(seen[0].headers["anthropic-version"] == "2023-06-01")
        #expect(seen[0].headers["Content-Type"] == "application/json")
        #expect(seen[0].body.contains("\"system\":\"S\""))
        // No cookie, no credentials, no referer.
        #expect(seen[0].headers["Cookie"] == nil && seen[0].headers["Authorization"] == nil && seen[0].headers["Referer"] == nil)
        #expect(GuardProtocol.state.unmarked.isEmpty)
    }

    @Test func aRequestWithoutACommandIsRefusedByTheGuard() async {
        let t = transport()
        let plan = RequestPlan(method: .get, url: "http://stub.invalid/anything", headers: [:])
        // Sent through a path that does not mark it (what an accidental request would look like).
        let session = URLSession(configuration: { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [GuardProtocol.self]; return c }())
        _ = t
        let result = try? await session.data(from: URL(string: plan.url)!)
        #expect(result == nil)
        #expect(GuardProtocol.state.unmarked == ["http://stub.invalid/anything"])
    }

    @Test func aRedirectIsNotFollowedAndIsReportedAsAnHttpError() async {
        let t = transport()
        GuardProtocol.state.reply = { _ in (302, ["Location": "http://other.invalid/steal"], []) }
        let error = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: t).chat(
                profile: profile(), apiKey: "TEST-KEY-NOT-REAL",
                request: ChatRequest(requestId: "r", mode: .factual, systemPrompt: "S", messages: [ChatMessage(.user, "Q")]), command: AiCommand.ask)
        }
        #expect(error?.code == .unknown)
        // The key went to one host only.
        #expect(GuardProtocol.state.seen.map(\.url) == ["http://stub.invalid/v1/messages"])
    }

    @Test func aNonHttpAddressIsRefusedBeforeAnyRequest() async {
        let t = transport()
        let error = await #expect(throws: URLError.self) {
            _ = try await t.send(RequestPlan(method: .get, url: "file:///etc/hosts", headers: [:]), command: "test")
        }
        #expect(error?.code == .unsupportedURL)
        #expect(GuardProtocol.state.seen.isEmpty)
    }

    @Test func cancellingTheTaskAbortsTheSessionRequest() async {
        let t = transport()
        // The protocol never answers `/slow`: the cancellation has to end the exchange.
        let task = Task { try await t.send(RequestPlan(method: .get, url: "http://stub.invalid/slow", headers: [:]), command: "test") }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let result = await task.result
        #expect({ if case .failure = result { return true } else { return false } }())
        try? await Task.sleep(for: .milliseconds(100))
        #expect(GuardProtocol.state.stopped.contains("http://stub.invalid/slow"))
        #expect(GuardProtocol.state.unmarked.isEmpty)
    }
}

@Suite struct KeysTests {
    @Test func theKeychainStoresReadsReplacesAndDeletesAKey() throws {
        let service = "io.fountainstudio.tests.\(UUID().uuidString)"
        let store = KeychainKeyStore(service: service)
        defer { try? store.delete(account: "profile-1"); try? store.delete(account: "profile-2") }
        #expect(try store.read(account: "profile-1") == nil)
        try store.write("TEST-KEY-ONE", account: "profile-1")
        try store.write("TEST-KEY-TWO", account: "profile-2")
        #expect(try store.read(account: "profile-1") == "TEST-KEY-ONE")
        try store.write("TEST-KEY-ONE-B", account: "profile-1")
        #expect(try store.read(account: "profile-1") == "TEST-KEY-ONE-B")
        #expect(try store.read(account: "profile-2") == "TEST-KEY-TWO")
        try store.delete(account: "profile-1")
        #expect(try store.read(account: "profile-1") == nil)
        try store.delete(account: "profile-1")  // deleting nothing is not an error
        #expect(try store.read(account: "profile-2") == "TEST-KEY-TWO")
    }

    @Test func aKeyIsNeverWrittenToUserDefaultsOrTheProfileJSON() throws {
        let suite = "io.fountainstudio.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AiProfileStore(defaults: defaults)
        let keys = AiKeys(store: MemoryKeyStore())
        var config = AiConfig.standard
        config.profiles[0].baseUrl = "http://localhost:8000"
        store.save(config)
        keys.set("TEST-KEY-NOT-REAL", for: "openai")
        #expect(keys.key(for: "openai") == "TEST-KEY-NOT-REAL")
        let dump = defaults.persistentDomain(forName: suite).map { "\($0)" } ?? ""
        #expect(!dump.contains("TEST-KEY"))
        #expect(!compactJSON(store.load().toJSON()).contains("TEST-KEY"))
        #expect(store.load() == config.onePerProvider())
    }

    @Test func whenTheKeychainRefusesTheKeyLivesInMemoryAndTheInterfaceCanSay() {
        struct Refusing: KeyStore {
            func read(account: String) throws -> String? { nil }
            func write(_ key: String, account: String) throws { throw KeychainError(status: -25293) }
            func delete(account: String) throws {}
        }
        let keys = AiKeys(store: Refusing())
        #expect(keys.set("TEST-KEY-NOT-REAL", for: "p") == false)
        #expect(keys.sessionOnly("p"))
        #expect(keys.key(for: "p") == "TEST-KEY-NOT-REAL")
        keys.remove("p")
        #expect(keys.key(for: "p") == nil)
        #expect(!keys.sessionOnly("p"))
    }

    @Test func profilesReadBackLikeTheElectronConfigWroteThem() throws {
        // The shape of `ai-settings.json` written by the Electron build (version 1), a profile without provider
        // or reasoning fields included.
        let electron = """
            {"version":1,"activeProfileId":"local","profiles":[{"id":"default","name":"OpenAI","provider":"openai","baseUrl":"https://api.openai.com","model":"gpt-5","timeoutMs":600000,"maxTokens":8192,"reasoningEnabled":false,"reasoningEffort":"auto"},{"id":"local","name":"Local","baseUrl":"http://localhost:8080","model":"qwen3","timeoutMs":300000,"maxTokens":4096}]}
            """
        let suite = "io.fountainstudio.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // As the Electron build wrote it: the shape reads as it is.
        let config = AiConfig.sanitize(try JSONValue.parse(electron))
        #expect(config.activeProfileId == "local")
        #expect(config.active.provider == .openai)
        #expect(config.active.baseUrl == "http://localhost:8080")
        #expect(config.active.reasoningEnabled == false && config.active.reasoningEffort == .auto)
        #expect(config.profiles.count == 2)
    }
}
