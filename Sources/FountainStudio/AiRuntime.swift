import FountainAI
import FountainCore
import Foundation

/// How the assistant reaches a model. In the app it is the real transport; with `--ai-stub` (mockup captures,
/// never in normal use) it is an in-process stub that replays canned answers: no socket is ever opened, the
/// Keychain and the owner's profiles are not touched.
@MainActor
enum AiRuntime {
    private(set) static var isStub = false
    private static var current: AiService?

    private static var currentSpeech: SpeechService?

    /// Reading aloud: the same transport rules (no redirect, a command name) as every other request.
    static var speech: SpeechService {
        if let currentSpeech { return currentSpeech }
        let speech = SpeechService(client: SpeechClient(transport: URLSessionTransport()), store: SpeechSettingsStore(), cache: .standard())
        currentSpeech = speech
        return speech
    }

    static func replaceSpeech(with speech: SpeechService) { currentSpeech = speech }

    static var service: AiService {
        if let current { return current }
        let transport = URLSessionTransport()
        let keychain = KeychainKeyStore()
        let service = AiService(
            client: AiClient(transport: transport), profiles: AiProfileStore(), keys: AiKeys(store: keychain),
            chatGPT: ChatGPTSession(transport: transport, store: keychain))
        observe(service)
        current = service
        return service
    }

    /// A change of the ChatGPT session or limit, from any thread, reaches the windows.
    private static func observe(_ service: AiService) {
        service.planChanged = { Task { @MainActor in NotificationCenter.default.post(name: .aiConfigChanged, object: nil) } }
    }

    /// Replaces the service by one that answers from memory. Profiles live in a throw-away defaults domain and the
    /// key in memory, so a capture leaves nothing behind.
    /// `chatGPT` (captures of the OpenAI states): `out` not signed in, `plan` on the plan, `welcome` right after
    /// the first sign-in, `limit` the plan's limit reached. The account is made up and lives in memory.
    static func installStub(pace: Int = 35, withKey: Bool = true, provider: ProviderKind = .anthropic, chatGPT: String? = nil) {
        isStub = true
        let suite = "io.fountainstudio.capture-stub"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let store = AiProfileStore(defaults: defaults)
        var claude = ConnectionProfile.preset(.anthropic, id: "anthropic", name: "Anthropic")
        claude.model = "claude-sonnet"
        claude.maxTokens = 8_000
        claude.timeoutMs = 300_000
        claude.reasoningEnabled = true
        var config = AiConfig(activeProfileId: claude.id, profiles: [claude])
        config.activate(provider)
        store.save(config)
        let keys = AiKeys(store: MemoryKeyStore())
        if withKey && chatGPT == nil { keys.set("TEST-KEY-NOT-REAL", for: config.activeProfileId, at: config.active.baseUrl) }
        let account = MemoryKeyStore()
        if let chatGPT, chatGPT != "out" {
            try? account.write(
                "{\"clientID\":\"oaiapp_capture\",\"subject\":\"capture\",\"email\":\"writer@example.com\",\"idToken\":\"-\",\"accessToken\":\"-\",\"refreshToken\":\"-\",\"expiresAt\":9000000000,\"scopes\":[\"\(ChatGPT.planScope)\"]}",
                account: "chatgpt.session")
            store.openAIAccess = .plan
            store.setPlanModels([ChatGPTModel(slug: "gpt-6.1-sol", name: "GPT-6.1 Sol")])
            store.planWelcomeShown = chatGPT != "welcome"
        }
        let service = AiService(
            client: AiClient(transport: StubScenario.transport(pace: pace)), profiles: store, keys: keys,
            chatGPT: ChatGPTSession(transport: StubScenario.transport(pace: pace), store: account))
        if chatGPT == "limit" { service.setPlanLimitReached(true) }
        observe(service)
        current = service
        // Speech too answers from memory: its settings in the throw-away domain, its cache in a temporary folder.
        let clips = FileManager.default.temporaryDirectory.appending(path: "fs-capture-readaloud", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: clips)
        currentSpeech = SpeechService(
            client: SpeechClient(transport: StubSpeech.transport()), store: SpeechSettingsStore(defaults: defaults),
            cache: ReadAloudCache(folder: clips))
    }

    /// Settings edits go to this service's profile store and keys.
    static func replace(with service: AiService) { current = service }
}

/// Canned answers, in the wire format of the profile's provider, chosen by the system prompt of the request.
enum StubScenario {
    static func transport(pace: Int) -> StubTransport {
        StubTransport { plan, _ in
            guard let body = plan.body, let json = (try? JSONValue.parse(body))?.objectValue else {
                // Models list / probe.
                return .json(plan.url.contains("/models") || plan.url.hasSuffix("/tags") ? "{\"data\":[{\"id\":\"claude-sonnet\"},{\"id\":\"claude-haiku\"}]}" : "{}")
            }
            let isProbe = (json["max_tokens"]?.numberValue ?? 99) <= 16 && json["stream"] == .bool(false)
            if isProbe { return .json("{\"model\":\"claude-sonnet\"}") }
            let system = systemPrompt(json)
            let user = lastUser(json)
            return stream(plan.url, answer(system: system, user: user), pace: pace)
        }
    }

    private static func systemPrompt(_ json: OrderedMap<JSONValue>) -> String {
        if let s = json["system"]?.stringValue { return s }
        if let first = json["messages"]?.arrayValue?.first?.objectValue, first["role"]?.stringValue == "system" { return first["content"]?.stringValue ?? "" }
        return ""
    }

    private static func lastUser(_ json: OrderedMap<JSONValue>) -> String {
        json["messages"]?.arrayValue?.last?.objectValue?["content"]?.stringValue ?? ""
    }

    private static func answer(system: String, user: String) -> String {
        if system.hasPrefix(String(synonymSystemPrompt.prefix(40))) {
            // The capture script selects a phrase of the French fixture: answers in its language.
            if user.contains("fauteuils") {
                return json(["suggestions": ["sièges pourpres", "fauteuils écarlates", "banquettes rouges", "rangées cramoisies", "velours rouge", "sièges de velours", "gradins rouges", "fauteuils de théâtre", "stalles rouges", "places rouges"]])
            }
            return json(["suggestions": ["countless points", "a sea of pixels", "myriad specks", "endless motes", "a swarm of lights", "galaxies of dots", "infinite points", "trillions of sparks", "a haze of dots", "constellations"]])
        }
        if system.hasPrefix(String(rewriteSystemPrompt.prefix(40))) {
            // The README capture selects a line of the English demo script (assets/readme).
            if user.contains("billions of dots") {
                return json(["variants": ["An ocean of luminescence. Billions of floating particles collide and merge, weaving ephemeral geometric structures into an organic web.", "A void saturated with light. Countless shimmering points pulse in sync, coalescing into fluid, living shapes.", "Pure radiance. A swarm of microscopic light-dots swirls and crystallizes, forming shifting silhouettes that breathe."]])
            }
            return "{\"variants\":[\"Des milliards de points, minuscules et blêmes, tremblent dans le noir.\",\"Une poussière de lumière, des milliards de points, dérive sans bruit.\",\"Des points par milliards, comme une neige de lumière immobile.\"]}"
        }
        if system.hasPrefix(String(characterNamesSystemPrompt.prefix(40))) {
            return json(["suggestions": ["Odile", "Margaux", "Solène", "Inès", "Colette", "Mireille"]])
        }
        if system.hasPrefix(String(bibleSystemPrompt.prefix(40))) {
            return "{\"fields\":{\"role\":\"Projectionniste du Royal, elle apprend que le cinéma ferme.\",\"wants\":\"Empêcher la fermeture.\",\"fears\":\"\",\"arc\":\"\",\"voice\":\"Directe, ironique.\",\"background\":\"\"}}"
        }
        func starts(_ prompt: String) -> Bool { system.hasPrefix(String(prompt.prefix(40))) }
        // Ask the universe (plan step 7): a RECORDED reply for the capture fixture (the step-5 project "The Last Signal"). One
        // citation per script, one from the other script, and one claim whose quote is nowhere in the scripts (it is dropped).
        if starts(universeSystemPrompt) {
            return """
                {"claims":[
                {"text":"Mara hears it first: three long, two short.","citations":[{"script":"The Last Signal.fountain","scene":"INT. RADIO REPAIR SHOP - NIGHT","quote":"Three long, two short. Again. Again."}]},
                {"text":"Ada hears the reverse, and only at sunset.","citations":[{"script":"The Last Signal.fountain","scene":"EXT. ROOFTOP - SUNSET","quote":"Two long, three short. Only at sunset."}]},
                {"text":"Jonas’s radio hums it before anyone records it.","citations":[{"script":"Spin-off/Static — Ep. 1.fountain","scene":"INT. RADIO REPAIR SHOP - DAY","quote":"It hums before he plugs it in."}]},
                {"text":"The pattern is sent from the old lighthouse.","citations":[{"script":"The Last Signal.fountain","scene":"EXT. ROOFTOP - SUNSET","quote":"The lighthouse sends it every night."}]}
                ],"notFound":true}
                """
        }
        // Canon extraction (plan step 8): a RECORDED reply for the capture fixture, only for the chunk that is the open script of the
        // capture (Spin-off/Static — Ep. 1): a new fact, a conflict with the fact the capture hook accepted first (`fact-capture-1`),
        // a place, a voice, and one whose quote is nowhere in the script (it is dropped).
        if starts(canonSystemPrompt) {
            guard user.contains("<script path=\"Spin-off/Static — Ep. 1.fountain\">") else { return "{\"facts\":[]}" }
            return """
                {"facts":[
                {"sheet":"JONAS","field":"role","statement":"Jonas repairs radios in a shop on Marrow Street.","quote":"Jonas bench-tests a dead radio.","scene":"INT. RADIO REPAIR SHOP - DAY","conflictsWith":null},
                {"sheet":"JONAS","field":"background","statement":"Mara and Jonas have known each other for years.","quote":"Nine years, Mara.","scene":"INT. RADIO REPAIR SHOP - DAY","conflictsWith":"fact-capture-1"},
                {"sheet":"RADIO REPAIR SHOP","field":"atmosphere","statement":"The radios on the bench hum before they are plugged in.","quote":"It hums before he plugs it in.","scene":"INT. RADIO REPAIR SHOP - DAY","conflictsWith":null},
                {"sheet":"MARA","field":"voice","statement":"Mara talks to the lens while she films.","quote":"talking to the lens","scene":"EXT. CITY STREET - DAWN","conflictsWith":null},
                {"sheet":"ADA","field":"role","statement":"Ada keeps the lighthouse.","quote":"The lighthouse sends it every night.","scene":"EXT. ROOFTOP - SUNSET","conflictsWith":null}
                ]}
                """
        }
        // Sparring partner (plan step 9): a RECORDED reply per kind for the capture fixture. Questions and options are one line each; the
        // contradictions cite the accepted fact's own source (and one cites a quote that is nowhere: it is dropped).
        if starts(sparringSystemPrompt(.questions)) || starts(sparringSystemPrompt(.contradictions)) || starts(sparringSystemPrompt(.options)) {
            if system.contains("check the idea against the accepted facts") {
                return """
                    {"items":[
                    {"text":"Jonas’s radio already hums the pattern before anyone films it.","citations":[{"script":"Spin-off/Static — Ep. 1.fountain","scene":"INT. RADIO REPAIR SHOP - DAY","quote":"It hums before he plugs it in."}]},
                    {"text":"The avenue’s lights blink once, together, whether or not Mara films them.","citations":[{"script":"Spin-off/Static — Ep. 1.fountain","scene":"EXT. CITY STREET - DAWN","quote":"the avenue's lights blink once, together"}]},
                    {"text":"Ada hears it only at sunset, never at dawn.","citations":[{"script":"The Last Signal.fountain","scene":"EXT. ROOFTOP - SUNSET","quote":"The pattern changes at dawn."}]}
                    ]}
                    """
            }
            if system.contains("ask three to five sharp questions") {
                return "{\"items\":[{\"text\":\"If it changes on camera, does it change when nobody films it?\",\"citations\":[]},{\"text\":\"Who decides it has changed: Mara, or the audience at home?\",\"citations\":[]},{\"text\":\"What does Jonas lose if the pattern stops being the same?\",\"citations\":[]}]}"
            }
            return "{\"items\":[{\"text\":\"Let the pattern change only when Mara looks away.\",\"citations\":[]},{\"text\":\"Make the change visible to the viewer but never to Mara.\",\"citations\":[]},{\"text\":\"Tie each change to one of Jonas’s radios.\",\"citations\":[]}]}"
        }
        if PromptLocale.allCases.contains(where: { starts(structuralRepetitionSystemPrompt($0)) }) {
            return "{\"items\":[{\"type\":\"repetition\",\"severity\":\"minor\",\"description\":\"Two scenes end on someone leaving the cinema without anything changing.\",\"references\":[{\"sceneNumber\":\"1\",\"heading\":\"INT. CINÉMA LE ROYAL - HALL - JOUR\",\"quote\":\"Le hall sent la moquette humide.\"},{\"sceneNumber\":\"3\",\"heading\":\"EXT. RUE DU ROYAL - AUBE\",\"quote\":\"Le rideau de fer est baissé.\"}],\"suggestion\":\"Let the second one end on a decision.\"}]}"
        }
        if user.hasPrefix("Question:") {
            return "The sentence names the projector twice in a row; the second mention adds nothing, so the rhythm drags. Cut it, or let the sound carry the second beat."
        }
        if PromptLocale.allCases.contains(where: { starts(voiceConsistencySystemPrompt($0)) }) { return "{\"items\":[]}" }
        return "{\"items\":[{\"type\":\"continuity\",\"severity\":\"major\",\"description\":\"Marc is a voice-over in the first scene, yet he answers Julie face to face in the third.\",\"references\":[{\"sceneNumber\":\"1\",\"heading\":\"INT. CINÉMA LE ROYAL - HALL - JOUR\",\"quote\":\"J’aurais préféré te le dire autrement.\"},{\"sceneNumber\":\"3\",\"heading\":\"EXT. RUE DU ROYAL - AUBE\",\"quote\":\"Il faut y aller.\"}],\"suggestion\":\"Decide whether Marc is on the phone or in the room.\"},{\"type\":\"chronology\",\"severity\":\"minor\",\"description\":\"The projector is already running at night in scene 2, but the hall of scene 1 is described as closed.\",\"references\":[{\"sceneNumber\":\"2\",\"heading\":\"INT. CINÉMA LE ROYAL - SALLE 2 - NUIT\",\"quote\":\"Julie s’assoit seule au milieu des fauteuils rouges.\"}],\"suggestion\":\"\"},{\"type\":\"location\",\"severity\":\"info\",\"description\":\"Scene 3 is set at dawn on the street, but the metal shutter is down: nobody has come out yet.\",\"references\":[{\"sceneNumber\":\"3\",\"heading\":\"EXT. RUE DU ROYAL - AUBE\",\"quote\":\"Julie fume.\"}],\"suggestion\":\"\"}]}"
    }

    private static func json(_ object: [String: [String]]) -> String {
        let key = object.keys.first!
        return "{\"\(key)\":[" + object[key]!.map { "\"\($0)\"" }.joined(separator: ",") + "]}"
    }

    /// The text as the provider of `url` streams it, in small pieces.
    private static func stream(_ url: String, _ text: String, pace: Int) -> StubTransport.Reply {
        let pieces = pieces(of: text, size: 18)
        func esc(_ s: String) -> String { compactJSON(.string(s)) }
        if url.contains("/v1/messages") {
            var out = "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\"}}\n\n"
            for p in pieces { out += "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\(esc(p))}}\n\n" }
            return .sse(out, pieces: max(1, pieces.count), delayMs: pace)
        }
        if url.contains("/api/chat") {
            let out = pieces.map { "{\"message\":{\"role\":\"assistant\",\"content\":\(esc($0))},\"done\":false}\n" }.joined()
            return .ndjson(out, pieces: max(1, pieces.count), delayMs: pace)
        }
        let out = pieces.map { "data: {\"choices\":[{\"delta\":{\"content\":\(esc($0))}}]}\n\n" }.joined() + "data: [DONE]\n\n"
        return .sse(out, pieces: max(1, pieces.count), delayMs: pace)
    }

    private static func pieces(of text: String, size: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if current.count >= size { out.append(current); current = "" }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}
