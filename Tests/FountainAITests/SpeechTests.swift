import FountainCore
import Foundation
import Testing

@testable import FountainAI

// The four speech APIs against `StubTransport`: the request bytes (checked by hand against the providers'
// documentation), the answers, the errors, and which key may leave (R2). Nothing here can reach a network.

struct SpeechTests {
    private let request = SpeechRequest(
        model: "", voice: "v1", text: "Say [emotion=happy] <sigh> |now|.", cues: [.angry, .whisper, .slow, .sigh], language: "en")

    private func speak(_ provider: SpeechProvider, _ model: String, _ reply: StubTransport.Reply, key: String = "TEST-KEY", request: SpeechRequest? = nil)
        async throws -> (RequestPlan, Data)
    {
        let stub = StubTransport { _, _ in reply }
        var r = request ?? self.request
        r.model = model
        let audio = try await SpeechClient(transport: stub).speak(r, provider: provider, localAddress: "http://localhost:8080", key: key)
        #expect(stub.requests.map(\.command) == ["speech.speak"])
        return (stub.requests[0].plan, audio)
    }

    private let json = ["Content-Type": "application/json"]

    @Test func mistral() async throws {
        let (plan, audio) = try await speak(.mistral, "voxtral-mini-tts-3-1", .json(#"{"audio_data":"UklGRg=="}"#))
        #expect(plan.method == .post)
        #expect(plan.url == "https://api.mistral.ai/v1/audio/speech")
        #expect(plan.headers == json.merging(["Authorization": "Bearer TEST-KEY"]) { a, _ in a })
        #expect(
            plan.body
                == #"{"model":"voxtral-mini-tts-3-1","input":"[emotion=angry][pace=slow][sigh]Say (emotion=happy) (sigh)  now .","voice_id":"v1","response_format":"wav","watermarking":true,"language":"en"}"#
        )
        #expect(audio == Data("RIFF".utf8))
    }

    @Test func elevenLabs() async throws {
        let (plan, audio) = try await speak(.elevenlabs, "eleven_v4", .init(chunks: [Data("ID3".utf8)]))
        #expect(plan.url == "https://api.elevenlabs.io/v1/text-to-speech/v1?output_format=mp3_44100_128")
        #expect(plan.headers == json.merging(["xi-api-key": "TEST-KEY"]) { a, _ in a })
        #expect(
            plan.body == #"{"text":"[angry] [whispers] [sighs] Say (emotion=happy) (sigh)  now .","model_id":"eleven_v4","language_code":"en"}"#)
        #expect(audio == Data("ID3".utf8))
        // No audio tag for a model that would read it, no language for multilingual v2.
        let (old, _) = try await speak(.elevenlabs, "eleven_multilingual_v2", .init(chunks: [Data("ID3".utf8)]))
        #expect(old.body == #"{"text":"Say (emotion=happy) (sigh)  now .","model_id":"eleven_multilingual_v2"}"#)
    }

    @Test func mistralGetsOneEmotionAndOnePaceForALine() {
        let request = SpeechRequest(model: "m", voice: "v", text: "Go.", cues: [.pause, .tired, .fast, .angry, .slow, .laugh])
        let body = MistralSpeech().speakPlan(request, key: "K").body ?? ""
        #expect(body.contains(#""input":"[emotion=tired][pace=fast][pause][laugh]Go.""#), "\(body)")
    }

    @Test func gemini() async throws {
        let (plan, audio) = try await speak(
            .google, "gemini-3.8-flash-tts",
            .json(#"{"candidates":[{"content":{"parts":[{"inlineData":{"mimeType":"audio/wav","data":"UklGRg=="}}]}}]}"#))
        #expect(plan.url == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash-tts:generateContent")
        #expect(plan.headers == json.merging(["x-goog-api-key": "TEST-KEY"]) { a, _ in a })
        #expect(
            plan.body
                == #"{"contents":[{"role":"user","parts":[{"text":"Say (emotion=happy) (sigh)  now .","speech_metadata":{"style":"angry tone, whispers, speaking slowly, sighing"}}]}],"generationConfig":{"responseModalities":["AUDIO"],"speechConfig":{"voiceConfig":{"voice":"v1"}}}}"#
        )
        #expect(audio == Data("RIFF".utf8))
    }

    @Test func localServer() async throws {
        let (plan, _) = try await speak(.local, "kokoro", .init(chunks: [Data("RIFF".utf8)]), key: "")
        #expect(plan.url == "http://localhost:8080/v1/audio/speech")
        #expect(plan.headers == json)
        #expect(
            plan.body
                == #"{"model":"kokoro","input":"Say (emotion=happy) (sigh)  now .","voice":"v1","instructions":"angry tone, whispers, speaking slowly, sighing","response_format":"wav"}"#
        )
        // No voice chosen, no direction: neither field is sent.
        let (bare, _) = try await speak(
            .local, "kokoro", .init(chunks: [Data("RIFF".utf8)]), request: SpeechRequest(model: "", voice: "", text: "Hi."))
        #expect(bare.body == #"{"model":"kokoro","input":"Hi.","response_format":"wav"}"#)
    }

    /// An unmatched parenthetical cannot reach a provider: the units carry only the vocabulary.
    @Test func aScriptIsNeverSentItsParentheticalsOrTags() async throws {
        let units = readingUnits(parseScreenplay("MARA\n(to the [whispers] man)\nKeep <break time=\"3s\" /> [shouting] out.\n"))
        for provider in [SpeechProvider.mistral, .elevenlabs, .google, .local] {
            let stub = StubTransport { _, _ in .json(#"{"audio_data":"UklGRg==","candidates":[{"content":{"parts":[{"inlineData":{"data":"UklGRg=="}}]}}]}"#) }
            let request = SpeechRequest(model: provider.models.first ?? "m", voice: "v", text: units[0].text, cues: units[0].cues)
            _ = try await SpeechClient(transport: stub).speak(request, provider: provider, localAddress: "http://localhost:8080", key: "K")
            let body = try #require(stub.requests[0].plan.body)
            #expect(!body.contains("to the"))
            #expect(!body.contains("[shouting]"))
            #expect(!body.contains("<break"))
            #expect(body.contains("(shouting) out."))
        }
    }

    // MARK: Voices

    private func voices(_ provider: SpeechProvider, _ pages: [String]) async throws -> ([SpeechVoice], [String]) {
        let stub = StubTransport { _, index in .json(pages[min(index, pages.count - 1)]) }
        let all = try await SpeechClient(transport: stub).voices(provider: provider, model: "m odel", localAddress: "http://localhost:8080", key: "K")
        #expect(stub.requests.allSatisfy { $0.command == "speech.voices" && $0.plan.method == .get && $0.plan.body == nil })
        return (all, stub.requests.map(\.plan.url))
    }

    @Test func voiceListsAreReadPageByPage() async throws {
        let (mistral, mistralURLs) = try await voices(
            .mistral,
            [
                #"{"data":[{"id":"1","slug":"voice_592","name":"Marie","languages":["fr_fr"],"gender":"female"}],"next_page_token":"a b"}"#,
                #"{"data":[{"id":"own","name":"Mine"}],"next_page_token":null}"#,
            ])
        #expect(mistral == [SpeechVoice(id: "voice_592", name: "Marie", detail: "fr_fr · female", language: "fr_fr"), SpeechVoice(id: "own", name: "Mine")])
        #expect(mistralURLs == ["https://api.mistral.ai/v2/audio/voices?page_size=100", "https://api.mistral.ai/v2/audio/voices?page_size=100&page_token=a%20b"])

        let (eleven, elevenURLs) = try await voices(
            .elevenlabs,
            [
                #"{"voices":[{"voice_id":"x","name":"George","labels":{"accent":"British","gender":"male","language":"en"}}],"has_more":true,"next_page_token":"t"}"#,
                #"{"voices":[],"has_more":false,"next_page_token":"u"}"#,
            ])
        #expect(eleven == [SpeechVoice(id: "x", name: "George", detail: "British · male", language: "en")])
        #expect(elevenURLs.count == 2)
        #expect(elevenURLs[1] == "https://api.elevenlabs.io/v2/voices?page_size=100&include_total_count=false&next_page_token=t")

        let (gemini, geminiURLs) = try await voices(
            .google, [#"{"voices":[{"id":"Kore","display_name":"Kore","language_code":"en-US","gender":"female"}]}"#])
        #expect(gemini == [SpeechVoice(id: "Kore", name: "Kore", detail: "female", language: "en-US")])
        let (camel, camelURLs) = try await voices(
            .google,
            [
                #"{"voices":[{"id":"voice_1","displayName":"Mine","languageCode":"fr-FR"}],"nextPageToken":"T"}"#,
                #"{"voices":[{"id":"Puck","displayName":"Puck"}]}"#,
            ])
        #expect(camel == [SpeechVoice(id: "voice_1", name: "Mine", language: "fr-FR"), SpeechVoice(id: "Puck", name: "Puck")])
        #expect(camelURLs.last?.hasSuffix("&page_token=T") == true)
        #expect(geminiURLs == ["https://generativelanguage.googleapis.com/v1beta/voices?page_size=1000"])

        let (local, localURLs) = try await voices(.local, [#"{"model":"m odel","voices":["aria","otto"]}"#])
        #expect(local.map(\.id) == ["aria", "otto"])
        #expect(localURLs == ["http://localhost:8080/v1/audio/voices?model=m%20odel"])
    }

    @Test func checkingAKeyAsksForOnePage() async throws {
        let stub = StubTransport { _, _ in .json(#"{"data":[],"next_page_token":"more"}"#) }
        try await SpeechClient(transport: stub).checkKey(provider: .mistral, model: "", localAddress: "", key: "K")
        #expect(stub.requests.map(\.command) == ["speech.testKey"])
    }

    // MARK: Errors

    private func failure(_ provider: SpeechProvider, _ reply: StubTransport.Reply, key: String = "SECRET-KEY", model: String = "m") async -> SpeechError? {
        let stub = StubTransport { _, _ in reply }
        do {
            _ = try await SpeechClient(transport: stub, timeout: .milliseconds(200), retryDelay: .zero).speak(
                SpeechRequest(model: model, voice: "v", text: "Hi."), provider: provider, localAddress: "http://localhost:8080", key: key)
            return nil
        } catch {
            return error as? SpeechError
        }
    }

    @Test(arguments: [
        (401, #"{"message":"Unauthorized"}"#, SpeechError.Code.keyRefused),
        (403, "{}", .keyRefused),
        (400, #"{"error":{"message":"API key not valid. Please pass a valid API key."}}"#, .keyRefused),
        (402, "{}", .noCredit),
        (401, #"{"detail":{"code":"insufficient_credits","message":"No credits"}}"#, .noCredit),
        (429, #"{"detail":{"code":"rate_limit_exceeded"}}"#, .busy),
        (503, "down", .busy),
        (422, #"{"detail":[{"msg":"bad"}]}"#, .textRefused),
        (404, #"{"detail":{"code":"voice_not_found","message":"No such voice"}}"#, .voiceUnavailable),
        (302, "", .unreachable),
    ] as [(Int, String, SpeechError.Code)])
    func statusesBecomeWhatTheAuthorIsTold(_ status: Int, _ body: String, _ code: SpeechError.Code) async {
        #expect(await failure(.elevenlabs, .json(body, status: status))?.code == code)
    }

    @Test func noKeyInAnError() async {
        let error = await failure(.mistral, .json(#"{"message":"Key SECRET-KEY is unknown"}"#, status: 401))
        #expect(error?.detail == "Key ••• is unknown")
        #expect(!String(describing: error).contains("SECRET-KEY"))
    }

    @Test func otherFailures() async {
        #expect(await failure(.mistral, .init(failure: .cannotConnectToHost))?.code == .unreachable)
        #expect(await failure(.mistral, .init(hangs: true))?.code == .unreachable)
        // The deadline also ends a body that stops half way.
        #expect(await failure(.elevenlabs, .init(chunks: [Data("ID".utf8), Data("3".utf8)], delayMs: 5_000))?.code == .unreachable)
        #expect(await failure(.mistral, .json("{}"))?.code == .badAnswer)
        #expect(await failure(.elevenlabs, .init(chunks: []))?.code == .badAnswer)
        #expect(await failure(.mistral, .json("{}"), key: "")?.code == .noKey)
        #expect(await failure(.local, .json("{}"), model: "")?.code == .noModel)
        #expect(await failure(.mac, .json("{}"))?.code == .voiceUnavailable)
    }

    @Test func cancellingCancelsAndSaysSo() async {
        let stub = StubTransport { _, _ in .init(hangs: true) }
        let task = Task {
            try await SpeechClient(transport: stub).speak(
                SpeechRequest(model: "m", voice: "v", text: "Hi."), provider: .mistral, localAddress: "", key: "K")
        }
        while stub.requests.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    // MARK: Settings and keys

    private func defaults() -> UserDefaults {
        let suite = testSuite("fs-speech")
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    @Test func settingsAreKeptWithoutAnyKey() {
        let defaults = defaults()
        let store = SpeechSettingsStore(defaults: defaults)
        #expect(store.load() == SpeechSettings())
        var settings = SpeechSettings()
        settings.provider = .local
        settings.models["local"] = "kokoro"
        settings.localAddress = "http://studio.local:9000"
        settings.actParentheticals = false
        settings.firstUseAnswered = true
        let keys = AiKeys(store: MemoryKeyStore())
        store.setKey("SECRET-KEY", for: .local, settings: &settings, keys: keys)
        #expect(store.load() == settings)
        #expect(settings.model(for: .local) == "kokoro")
        #expect(settings.model(for: .mistral) == "voxtral-mini-tts-3-1")
        #expect(defaults.string(forKey: "speech.config")?.contains("SECRET") == false)
        defaults.set(#"{"provider":"openai","localAddress":"file:///x"}"#, forKey: "speech.config")
        #expect(store.load() == SpeechSettings())
    }

    @Test func aKeyOnlyGoesWhereItWasEnteredFor() {
        let store = SpeechSettingsStore(defaults: defaults())
        let memory = MemoryKeyStore()
        let keys = AiKeys(store: memory)
        var settings = SpeechSettings()
        var helpers = AiConfig(activeProfileId: "mistral", profiles: [.preset(.mistral, id: "mistral", name: "Mistral")])
        #expect(store.key(for: .mistral, settings: settings, helpers: helpers, keys: keys) == nil)

        // The Helpers key of the same account, at the official origin only.
        keys.set("HELPERS", for: "mistral")
        #expect(store.key(for: .mistral, settings: settings, helpers: helpers, keys: keys)! == ("HELPERS", true))
        #expect(store.key(for: .elevenlabs, settings: settings, helpers: helpers, keys: keys) == nil)
        helpers.profiles[0].baseUrl = "https://proxy.example.com"
        #expect(store.key(for: .mistral, settings: settings, helpers: helpers, keys: keys) == nil)

        // "Use another": the speech account.
        store.setKey("SPEECH", for: .mistral, settings: &settings, keys: keys)
        #expect((try? memory.read(account: "speech.mistral")) == "SPEECH")
        #expect((try? memory.read(account: "helpers.mistral")) == "HELPERS")
        #expect(store.key(for: .mistral, settings: settings, helpers: helpers, keys: keys)! == ("SPEECH", false))

        // The local server: the key stays with the address it was entered for.
        store.setKey("LOCAL", for: .local, settings: &settings, keys: keys)
        #expect(store.key(for: .local, settings: settings, helpers: helpers, keys: keys)! == ("LOCAL", false))
        settings.localAddress = "http://elsewhere:8080"
        #expect(store.key(for: .local, settings: settings, helpers: helpers, keys: keys) == nil)
        helpers.profiles.append(.preset(.local, id: "local", name: "Local"))
        keys.set("HELPERS-LOCAL", for: "local", at: "http://localhost:8080")
        #expect(store.key(for: .local, settings: settings, helpers: helpers, keys: keys) == nil)
        settings.localAddress = "http://localhost:8080"
        store.setKey("", for: .local, settings: &settings, keys: keys)
        #expect(store.key(for: .local, settings: settings, helpers: helpers, keys: keys)! == ("HELPERS-LOCAL", true))
        #expect(store.key(for: .mac, settings: settings, helpers: helpers, keys: keys) == nil)
    }
}
