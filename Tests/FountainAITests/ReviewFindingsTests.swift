import FountainCore
import Foundation
import Testing

@testable import FountainAI

// What the independent review of read aloud, the AI settings and the ChatGPT sign-in found: one witness each.

private let pages = CallbackPages(received: "RECEIVED", declined: "DECLINED", refused: "REFUSED")

/// M3: an answer to a renewal that was overtaken is not stored.
@Suite struct ChatGPTOvertakenRenewalTests {
    /// Signed in with an expired token, the next renewal slow enough to be overtaken.
    private func expired() async throws -> (FakeOpenAI, RecordingKeyStore, ChatGPTSession) {
        let server = FakeOpenAI(), store = RecordingKeyStore()
        let session = ChatGPTSession(transport: server, store: store, retryDelay: .milliseconds(1))
        server.expiresIn = 0
        _ = try await session.signIn(pages: pages, timeout: .seconds(10), openBrowser: server.openBrowser)
        server.expiresIn = 3_600
        server.refreshDelayMs = 300
        return (server, store, session)
    }

    private func renewalStarted(_ server: FakeOpenAI) async throws {
        while server.requests(to: ChatGPT.tokenURL).count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aSignOutElsewhereIsNotUndoneByALateRenewal() async throws {
        let (server, store, session) = try await expired()
        let renewal = Task { try await session.accessToken() }
        try await renewalStarted(server)
        // Another copy of the app signs out.
        try store.delete(account: "chatgpt.session")
        await #expect(throws: ChatGPTError.signedOut) { _ = try await renewal.value }
        #expect(store.all["chatgpt.session"] == nil && !session.status.signedIn)
        // The tokens just issued are not left usable.
        let revoke = try #require(server.requests(to: "https://auth.openai.com/test/revoke").first)
        #expect(formFields(revoke.body)["token"] == server.refreshTokens.last)
    }

    @Test func aNewSessionIsNotReplacedByALateRenewal() async throws {
        let (server, store, session) = try await expired()
        let renewal = Task { try await session.accessToken() }
        try await renewalStarted(server)
        let other = ChatGPTTokens(
            clientID: server.issuedClientID, subject: "user-1", email: nil, idToken: "i", accessToken: "OTHER-ACCESS",
            refreshToken: "OTHER-REFRESH", expiresAt: Date().timeIntervalSince1970 + 3_600, scopes: [ChatGPT.planScope])
        let record = String(decoding: try JSONEncoder().encode(other), as: UTF8.self)
        try store.write(record, account: "chatgpt.session")
        #expect(try await renewal.value == "OTHER-ACCESS")
        #expect(store.all["chatgpt.session"] == record)
        // Revoking now could end the session that replaced this one.
        #expect(server.requests(to: "https://auth.openai.com/test/revoke").isEmpty)
    }
}

/// M4: a key is never found for another origin than the one it was entered for, whatever the Keychain refuses.
@Suite struct KeyOriginTests {
    private let suite = testSuite("io.fountainstudio.tests.keyorigin")

    @Test func aRefusedWriteDoesNotHandTheOldServerKeyToTheNewAddress() {
        let chain = RecordingKeyStore()
        let store = SpeechSettingsStore(defaults: UserDefaults(suiteName: suite)!)
        var settings = SpeechSettings()
        settings.localAddress = "http://a.local:1"
        store.setKey("KEY-A", for: .local, settings: &settings, keys: AiKeys(store: chain))
        settings.localAddress = "http://b.local:2"
        chain.failWrites = true
        #expect(store.setKey("KEY-B", for: .local, settings: &settings, keys: AiKeys(store: chain)) == false)
        // The next launch: only what the Keychain holds.
        chain.failWrites = false
        let none = AiConfig(activeProfileId: "", profiles: [])
        #expect(store.key(for: .local, settings: store.load(), helpers: none, keys: AiKeys(store: chain)) == nil)
    }

    @Test func aRefusedDeleteDoesNotMoveTheHelpersKeyToTheNewAddress() {
        let chain = RecordingKeyStore()
        let profiles = AiProfileStore(defaults: UserDefaults(suiteName: suite)!)
        var profile = ConnectionProfile.preset(.local, id: "local", name: "Local")
        profile.baseUrl = "http://a.local:1"
        let config = AiConfig(activeProfileId: "local", profiles: [profile])
        profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: "local", key: "KEY-A")], keys: AiKeys(store: chain))
        chain.failDeletes = true
        profile.baseUrl = "http://b.local:2"
        profiles.apply(AiConfig(activeProfileId: "local", profiles: [profile]), keys: AiKeys(store: chain))
        var speech = SpeechSettings()
        speech.localAddress = "http://b.local:2"
        let found = SpeechSettingsStore(defaults: UserDefaults(suiteName: suite)!)
            .key(for: .local, settings: speech, helpers: profiles.load(), keys: AiKeys(store: chain))
        #expect(found == nil)
    }
}

/// M6: Mistral ends the audio early after a tag before a long sentence.
@Suite struct MistralLongSentenceTests {
    private func input(_ text: String) -> String {
        let request = SpeechRequest(model: "m", voice: "v", text: text, cues: [.angry, .slow, .sigh, .pause])
        let body = MistralSpeech().speakPlan(request, key: "K").body ?? ""
        return (try? JSONValue.parse(body))?.objectValue?["input"]?.stringValue ?? ""
    }

    @Test func emotionAndPaceAreLeftOutWhenTheFirstSentenceIsLong() {
        let long = String(repeating: "a", count: 120) + "."
        #expect(input(long) == "[sigh][pause]" + long)
        // The first sentence only counts.
        let short = String(repeating: "a", count: 119) + "."
        #expect(input(short + " " + long) == "[emotion=angry][pace=slow][sigh][pause]" + short + " " + long)
        // A point inside a word or a number ends nothing.
        let number = "It is 3.14 " + String(repeating: "a", count: 130)
        #expect(input(number) == "[sigh][pause]" + number)
    }
}

/// Minor 1: a busy provider is asked again, twice at most.
@Suite struct SpeechRetryTests {
    private func speak(_ stub: StubTransport, retryDelay: Duration = .milliseconds(1)) async throws -> Data {
        try await SpeechClient(transport: stub, retryDelay: retryDelay).speak(
            SpeechRequest(model: "m", voice: "v", text: "Hi."), provider: .elevenlabs, localAddress: "", key: "K")
    }

    private func refused(_ status: Int, _ after: String? = "0") -> StubTransport.Reply {
        .init(status: status, headers: after.map { ["Retry-After": $0] } ?? [:], chunks: [Data("{}".utf8)])
    }

    @Test(arguments: [429, 503])
    func twoRetriesAtMost(status: Int) async throws {
        let once = StubTransport { _, index in index == 0 ? self.refused(status) : .init(chunks: [Data("ID3".utf8)]) }
        #expect(try await speak(once) == Data("ID3".utf8) && once.requests.count == 2)
        let always = StubTransport { _, _ in self.refused(status, nil) }
        await #expect(throws: SpeechError(.busy)) { _ = try await speak(always) }
        #expect(always.requests.count == 3)
    }

    @Test func nothingElseIsRetriedNorALongWaitHonoured() async {
        for reply in [refused(500), refused(429, "21"), StubTransport.Reply(status: 429, chunks: [Data(#"{"detail":{"code":"quota_exceeded"}}"#.utf8)])] {
            let stub = StubTransport { _, _ in reply }
            _ = try? await speak(stub)
            #expect(stub.requests.count == 1)
        }
    }

    @Test func cancellingEndsTheWait() async throws {
        let stub = StubTransport { _, _ in self.refused(429, "20") }
        let task = Task { try await speak(stub) }
        while stub.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(start.duration(to: .now) < .seconds(5) && stub.requests.count == 1)
    }
}

/// Minors 3, 5 and 6: voices of several languages, and what an error offers.
@Suite struct SpeechVoiceAndErrorTests {
    @Test func everyLanguageOfAVoiceCountsByItsPrimarySubtag() async throws {
        let stub = StubTransport { _, _ in .json(#"{"data":[{"slug":"a","name":"A","languages":["en_us","fr_fr"]}]}"#) }
        let voice = try #require(
            try await SpeechClient(transport: stub).voices(provider: .mistral, model: "", localAddress: "", key: "K").first)
        #expect(voice.speaks("fr") && voice.speaks("en") && !voice.speaks("de"))
        #expect(!SpeechVoice(id: "p", name: "P", language: "fil-PH").speaks("fi"))
    }

    @Test func anUnknownVoiceIsSaidAsSuchOnlineOnly() async {
        let stub = StubTransport { _, _ in .json("{}", status: 404) }
        let request = SpeechRequest(model: "m", voice: "v", text: "Hi.")
        for (provider, code) in [(SpeechProvider.mistral, SpeechError.Code.voiceUnavailable), (.local, .textRefused)] {
            await #expect(throws: SpeechError(code)) {
                _ = try await SpeechClient(transport: stub).speak(request, provider: provider, localAddress: "http://localhost:8080", key: "K")
            }
        }
    }
}

/// M4, what was stored before the address was part of the account: still found, for its own origin only.
@Suite struct UnboundKeyTests {
    private let suite = testSuite("io.fountainstudio.tests.unbound")

    private func profile(_ address: String) -> AiConfig {
        var profile = ConnectionProfile.preset(.local, id: "local", name: "Local")
        profile.baseUrl = address
        return AiConfig(activeProfileId: "local", profiles: [profile])
    }

    @Test func theHelpersKeyMovesToTheOriginItHadWhateverIsRefusedFirst() {
        for refusal in ["none", "reads", "writes", "deletes"] {
            let suite = testSuite("io.fountainstudio.tests.unbound")
            let chain = RecordingKeyStore()
            let profiles = AiProfileStore(defaults: UserDefaults(suiteName: suite)!)
            profiles.save(profile("http://a.local:1"))
            try? chain.write("KEY-A", account: "helpers.local")
            chain.failReads = refusal == "reads"
            chain.failWrites = refusal == "writes"
            chain.failDeletes = refusal == "deletes"
            profiles.migrate(keys: AiKeys(store: chain))
            chain.failReads = false
            chain.failWrites = false
            // The address changes before the next launch: the old key must not be taken for the new one.
            profiles.save(profile("http://b.local:2"))
            let keys = AiKeys(store: chain)
            profiles.migrate(keys: keys)
            #expect(keys.key(for: "local", at: "http://a.local:1") == "KEY-A", "\(refusal)")
            #expect(keys.key(for: "local", at: "http://b.local:2") == nil, "\(refusal)")
        }
    }

    @Test func aRemovedKeyDoesNotComeBack() {
        let chain = RecordingKeyStore()
        let profiles = AiProfileStore(defaults: UserDefaults(suiteName: suite)!)
        profiles.save(profile("http://a.local:1"))
        try? chain.write("KEY-A", account: "helpers.local")
        chain.failWrites = true
        profiles.migrate(keys: AiKeys(store: chain))
        chain.failWrites = false
        let keys = AiKeys(store: chain)
        profiles.apply(profiles.load(), keyUpdates: [AiKeyUpdate(profileId: "local", key: nil)], keys: keys)
        profiles.migrate(keys: keys)
        #expect(keys.key(for: "local", at: "http://a.local:1") == nil && chain.all.isEmpty)
    }

    @Test(arguments: [false, true])
    func theSpeechKeyIsFoundForItsOwnOriginOnly(refusesDeletes: Bool) {
        let chain = RecordingKeyStore()
        let store = SpeechSettingsStore(defaults: UserDefaults(suiteName: suite)!)
        var settings = SpeechSettings()
        settings.localAddress = "http://a.local:1"
        settings.localKeyOrigin = "http://a.local:1"
        store.save(settings)
        try? chain.write("OLD", account: "speech.local")
        let none = AiConfig(activeProfileId: "", profiles: [])
        let keys = AiKeys(store: chain)
        #expect(store.key(for: .local, settings: settings, helpers: none, keys: keys)?.key == "OLD")
        var moved = settings
        moved.localAddress = "http://b.local:2"
        #expect(store.key(for: .local, settings: moved, helpers: none, keys: keys) == nil)
        // Removed at its own origin, whether or not the Keychain lets the old item go.
        chain.failDeletes = refusesDeletes
        store.setKey("", for: .local, settings: &settings, keys: keys)
        #expect(store.key(for: .local, settings: store.load(), helpers: none, keys: AiKeys(store: chain)) == nil)
    }
}

/// Minors 15 to 18.
@Suite struct ChatGPTKeychainRefusalTests {
    private func signedIn() async throws -> (FakeOpenAI, RecordingKeyStore, ChatGPTSession) {
        let server = FakeOpenAI(), store = RecordingKeyStore()
        let session = ChatGPTSession(transport: server, store: store, retryDelay: .milliseconds(1))
        _ = try await session.signIn(pages: pages, timeout: .seconds(10), openBrowser: server.openBrowser)
        return (server, store, session)
    }

    @Test func aSignOutTheKeychainRefusesIsAFailure() async throws {
        let (_, store, session) = try await signedIn()
        store.failDeletes = true
        await #expect(throws: ChatGPTError.storage) { try await session.signOut() }
        #expect(store.all["chatgpt.session"] != nil)
    }

    @Test func anUnreadableKeychainIsNotAnEmptyOne() async throws {
        let (server, store, session) = try await signedIn()
        let before = store.all
        store.failReads = true
        await #expect(throws: ChatGPTError.storage) {
            try await session.signIn(pages: pages, timeout: .seconds(10), openBrowser: server.openBrowser)
        }
        await #expect(throws: ChatGPTError.storage) { try await session.forgetAccount() }
        await #expect(throws: ChatGPTError.storage) { _ = try await session.accessToken() }
        #expect(store.all == before)
    }

    @Test func aRejectedClientIsNotANetworkFailure() async throws {
        let server = FakeOpenAI(), store = RecordingKeyStore()
        let session = ChatGPTSession(transport: server, store: store, retryDelay: .milliseconds(1))
        server.expiresIn = 0
        _ = try await session.signIn(pages: pages, timeout: .seconds(10), openBrowser: server.openBrowser)
        server.refreshAnswer = .reject("invalid_client")
        await #expect(throws: ChatGPTError.clientRejected) { _ = try await session.accessToken() }
        server.rejectsCode = "invalid_client"
        await #expect(throws: ChatGPTError.clientRejected) {
            try await session.signIn(pages: pages, timeout: .seconds(10), openBrowser: server.openBrowser)
        }
    }
}
