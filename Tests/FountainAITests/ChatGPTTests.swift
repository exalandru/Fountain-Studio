import FountainCore
import Foundation
import Testing

@testable import FountainAI

// Sign in with ChatGPT against a fake server (`ChatGPTFakeServer.swift`): sign-in and its refusals, the session,
// plan requests, and what never happens to a token.

private let pages = CallbackPages(received: "RECEIVED", declined: "DECLINED", refused: "REFUSED")

private struct Rig {
    let server = FakeOpenAI()
    let store = RecordingKeyStore()
    let session: ChatGPTSession
    let service: AiService
    let keys: AiKeys
    let profiles: AiProfileStore
    let suite = testSuite("io.fountainstudio.tests.chatgpt")

    init() {
        session = ChatGPTSession(transport: server, store: store, retryDelay: .milliseconds(1))
        keys = AiKeys(store: MemoryKeyStore())
        profiles = AiProfileStore(defaults: UserDefaults(suiteName: suite)!)
        service = AiService(client: AiClient(transport: server), profiles: profiles, keys: keys, chatGPT: session)
        service.planRetryDelay = .milliseconds(1)
    }

    var defaults: [String: Any] { UserDefaults.standard.persistentDomain(forName: suite) ?? [:] }
    func cleanup() { UserDefaults.standard.removePersistentDomain(forName: suite) }

    func signIn(timeout: Duration = .seconds(10)) async throws -> Bool {
        try await session.signIn(pages: pages, timeout: timeout, openBrowser: server.openBrowser)
    }

    /// Signed in, on the plan.
    func ready() async throws {
        #expect(try await signIn())
        profiles.openAIAccess = .plan
        try await service.refreshPlanModels()
    }

    func ask(_ reasoning: ChatRequest.Reasoning = .disabled) async throws -> String {
        try await service.complete(
            ChatRequest(mode: .creative, systemPrompt: "SYSTEM", messages: [ChatMessage(.user, "Hi")], temperature: 0.7, reasoning: reasoning),
            command: AiCommand.ask, onEvent: { _ in })
    }

    var stored: ChatGPTTokens? {
        store.all["chatgpt.session"].flatMap { try? JSONDecoder().decode(ChatGPTTokens.self, from: Data($0.utf8)) }
    }

    /// No token anywhere but in the one Keychain record.
    func expectNoTokenOutsideTheRecord(_ texts: [String] = []) {
        let secrets = server.accessTokens + server.refreshTokens + server.idTokens
        let elsewhere = store.all.filter { $0.key != "chatgpt.session" }.map(\.value) + ["\(defaults)"] + texts + server.pages
        for secret in secrets {
            #expect(!elsewhere.contains { $0.contains(secret) })
        }
    }
}

private func expectError<T>(_ expected: ChatGPTError, _ body: () async throws -> T) async {
    do {
        _ = try await body()
        Issue.record("expected \(expected)")
    } catch { #expect(error as? ChatGPTError == expected) }
}

private func expectCode<T>(_ code: AiErrorCode, _ body: () async throws -> T) async {
    do {
        _ = try await body()
        Issue.record("expected \(code)")
    } catch { #expect((error as? AiError)?.code == code, "\(error)") }
}

@Suite struct ChatGPTSignInTests {
    @Test func signInSendsTheDocumentedRequestsAndKeepsTheTokensInOneRecord() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        #expect(try await rig.signIn())
        let query = try #require(rig.server.authorizeQueries.first)
        #expect(Set(query.keys) == ["client_id", "agent_name_hint", "ext_agent_host_id", "response_type", "redirect_uri", "scope", "resource", "state", "nonce", "code_challenge_method", "code_challenge"])
        #expect(query["client_id"] == "dynamic_agent_client")
        #expect(query["agent_name_hint"] == "Fountain Studio")
        #expect(query["response_type"] == "code")
        #expect(query["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        #expect(query["resource"] == "https://api.openai.com/v1")
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["ext_agent_host_id"]?.hasPrefix("urn:uuid:") == true)
        #expect(query["redirect_uri"]?.wholeMatch(of: /http:\/\/127\.0\.0\.1:\d+\/auth\/callback/) != nil)
        // 32 random bytes each.
        #expect(query["state"]?.count == 43 && query["nonce"]?.count == 43 && query["code_challenge"]?.count == 43)

        // The exchange: the issued client ID (not the registration one), the verifier that hashes to the challenge,
        // no secret (the fake server refuses otherwise, and the sign-in succeeded).
        let exchange = formFields(rig.server.requests(to: ChatGPT.tokenURL).first?.body)
        #expect(Set(exchange.keys) == ["grant_type", "client_id", "code", "code_verifier", "redirect_uri", "resource"])
        #expect(exchange["client_id"] == "oaiapp_TEST")
        #expect(pkceChallenge(exchange["code_verifier"]!) == query["code_challenge"])

        #expect(Set(rig.store.all.keys) == ["chatgpt.session", "chatgpt.registration"])
        #expect(rig.stored?.clientID == "oaiapp_TEST" && rig.stored?.planEnabled == true)
        #expect(rig.session.status == ChatGPTStatus(signedIn: true, planEnabled: true, email: "writer@example.com", registered: true))
        rig.expectNoTokenOutsideTheRecord()
        #expect("\(rig.stored!) \(String(reflecting: rig.stored!))".contains("ACCESS-") == false)

        // The page: fixed text, nothing of the request.
        try await Task.sleep(for: .milliseconds(100))
        let page = try #require(rig.server.pages.first)
        #expect(page.contains("RECEIVED") && !page.contains(query["state"]!) && !page.contains("code-") && !page.contains("oaiapp"))
    }

    @Test func aReturningSignInReusesTheIssuedClientAndTheHost() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        _ = try await rig.signIn()
        try await rig.session.signOut()
        _ = try await rig.signIn()
        let first = rig.server.authorizeQueries[0], second = rig.server.authorizeQueries[1]
        #expect(second["client_id"] == "oaiapp_TEST")
        #expect(second["agent_name_hint"] == nil)
        // The ID token was cleared at sign-out: no hint of it.
        #expect(second["id_token_hint"] == nil)
        #expect(second["login_hint"] == "writer@example.com")
        #expect(second["ext_agent_host_id"] == first["ext_agent_host_id"])
        #expect(second["state"] != first["state"] && second["nonce"] != first["nonce"] && second["code_challenge"] != first["code_challenge"])
    }

    @Test func theAuthorDecliningStoresNothingAndExchangesNothing() async {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.server.browser = .deny
        await expectError(.denied) { try await rig.signIn() }
        #expect(rig.stored == nil && rig.server.requests(to: ChatGPT.tokenURL).isEmpty)
    }

    @Test func aWrongStateIsRefusedAndTheAttemptEndsByItself() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.server.browser = .wrongState
        await expectError(.timedOut) { try await rig.signIn(timeout: .milliseconds(400)) }
        #expect(rig.stored == nil && rig.server.requests(to: ChatGPT.tokenURL).isEmpty)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.server.pages.first?.contains("400") == true)
        #expect(rig.server.pages.first?.contains("forged-state") == false)
    }

    @Test(arguments: [
        (FakeOpenAI.IDFlaw.nonce, IdentityFailure.nonce), (.signature, .signature), (.audience, .audience), (.issuer, .issuer),
        (.expired, .expired), (.algorithmNone, .algorithm), (.algorithmHMAC, .algorithm), (.unknownKey, .key),
    ])
    func anIDTokenThatDoesNotVerifyStoresNothing(flaw: FakeOpenAI.IDFlaw, reason: IdentityFailure) async {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.server.flaw = flaw
        await expectError(.identity(reason)) { try await rig.signIn() }
        #expect(rig.stored == nil && !rig.session.status.signedIn)
    }

    @Test func anotherAccountThanTheRegisteredOneIsRefusedUntilItIsForgotten() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        _ = try await rig.signIn()
        try await rig.session.signOut()
        rig.server.flaw = .otherSubject
        await expectError(.otherAccount) { try await rig.signIn() }
        #expect(rig.stored == nil)
        try await rig.session.forgetAccount()
        #expect(!rig.session.status.registered)
        _ = try await rig.signIn()
        #expect(rig.stored?.subject == "user-2")
        #expect(rig.server.authorizeQueries.last?["client_id"] == "dynamic_agent_client")
        #expect(rig.server.authorizeQueries.last?["ext_agent_host_id"] == rig.server.authorizeQueries.first?["ext_agent_host_id"])
    }

    @Test func signedInWithoutThePlanScopeCanEnableItWithConsent() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.server.grantedScopes = "openid profile email"
        #expect(try await rig.signIn() == false)
        #expect(rig.session.status.signedIn && !rig.session.status.planEnabled)
        rig.profiles.openAIAccess = .plan
        await expectCode(.planNotEnabled) { try await rig.ask() }
        #expect(rig.server.requests(to: ChatGPT.responsesURL).isEmpty)
        rig.server.grantedScopes = ChatGPT.scopes
        #expect(try await rig.signIn())
        #expect(rig.server.authorizeQueries[1]["prompt"] == "consent")
        #expect(rig.server.authorizeQueries[1]["id_token_hint"] == rig.server.idTokens.first)
        #expect(rig.server.authorizeQueries[1]["scope"] == ChatGPT.scopes)
    }

    @Test func theListenerIsBoundToTheLoopbackAndTakesOneValidCallbackOnly() async throws {
        let listener = try LoopbackListener()
        #expect(listener.boundAddress == "127.0.0.1")
        let port = listener.port
        async let answer = listener.callback(state: "STATE", pages: pages, timeout: .seconds(10))
        for (target, method, host) in [
            ("/", "GET", nil), ("/callback?state=STATE&code=a", "GET", nil), ("/auth/callback?state=WRONG&code=a", "GET", nil),
            ("/auth/callback?code=a", "GET", nil), ("/auth/callback?state=STATE", "GET", nil), ("/auth/callback?state=STATE&code=a", "POST", nil),
            ("/auth/callback?state=STATE&code=a", "GET", "evil.example"), ("/auth/callback?state=STATE&state=STATE&code=a", "GET", nil),
            ("/auth/callback?state=WRONG&code=<script>x</script>", "GET", nil),
        ] as [(String, String, String?)] {
            let refused = try #require(await loopback(port: port, target: target, method: method, host: host))
            #expect(refused.status == 400, "\(method) \(target)")
            #expect(!refused.body.contains("<script>") && !refused.body.contains("STATE"))
        }
        let accepted = try #require(await loopback(port: port, target: "/auth/callback?state=STATE&code=good&x=%3Cb%3E"))
        #expect(accepted.status == 200 && accepted.body.contains("RECEIVED") && !accepted.body.contains("good"))
        #expect(accepted.body.contains("Cache-Control: no-store"))
        #expect(try await answer["code"] == "good")
        // Closed: nothing answers any more.
        #expect(await loopback(port: port, target: "/auth/callback?state=STATE&code=again") == nil)
    }

    @Test func theListenerClosesAtItsTimeLimitAndOnCancel() async throws {
        let timed = try LoopbackListener()
        await expectError(.timedOut) { try await timed.callback(state: "S", pages: pages, timeout: .milliseconds(150)) }
        #expect(await loopback(port: timed.port, target: "/auth/callback?state=S&code=a") == nil)

        let cancelled = try LoopbackListener()
        let task = Task { try await cancelled.callback(state: "S", pages: pages, timeout: .seconds(30)) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await expectError(.cancelled) { try await task.value }
        #expect(await loopback(port: cancelled.port, target: "/auth/callback?state=S&code=a") == nil)
    }
}

@Suite struct ChatGPTSessionTests {
    @Test func twoRequestsWithAnExpiredTokenRenewOnceAndStoreTheRotationFirst() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.server.expiresIn = 0
        try await rig.ready()
        let renewalsBefore = rig.server.refreshTokens.count
        let server = rig.server, store = rig.store
        server.expiresIn = 3_600
        server.refreshDelayMs = 150
        let seen = Seen()
        server.onResponsesRequest = { _ in
            // When the new access token is used, the new refresh token is already in the Keychain.
            seen.add((try? store.read(account: "chatgpt.session"))??.contains(server.refreshTokens.last!) == true)
        }
        // Expired again (the model list above renewed it).
        var tokens = try #require(rig.stored)
        tokens.expiresAt = 0
        try store.write(String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self), account: "chatgpt.session")
        let before = server.requests(to: ChatGPT.tokenURL).count
        async let one = rig.ask()
        async let two = rig.ask()
        _ = try await (one, two)
        #expect(server.requests(to: ChatGPT.tokenURL).count == before + 1)
        #expect(seen.values == [true, true])
        #expect(server.refreshTokens.count == renewalsBefore + 1)
        let refresh = formFields(server.requests(to: ChatGPT.tokenURL).last?.body)
        #expect(Set(refresh.keys) == ["grant_type", "client_id", "refresh_token", "resource"])
        #expect(refresh["client_id"] == "oaiapp_TEST")
        #expect(server.requests(to: ChatGPT.responsesURL).allSatisfy { $0.headers["Authorization"] == "Bearer " + server.accessTokens.last! })
    }

    @Test(arguments: ["refresh_token_reused", "invalid_grant", "refresh_token_expired", "refresh_token_invalidated"])
    func aRejectedRefreshSignsOutAndLeavesTheAPIKey(code: String) async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.keys.set("SAVED-KEY", for: "openai")
        try await rig.ready()
        rig.server.responses = [.json("{\"detail\":\"no\"}", status: 401)]
        rig.server.refreshAnswer = .reject(code)
        await expectCode(.planSignIn) { try await rig.ask() }
        #expect(rig.stored == nil)
        #expect(rig.keys.key(for: "openai") == "SAVED-KEY")
        // No silent change of who pays: still on the plan, the key is not used.
        #expect(rig.service.openAIAccess == .plan && !rig.service.isReady)
        let sent = rig.server.requests.count
        await expectCode(.planSignIn) { try await rig.ask() }
        #expect(rig.server.requests.count == sent)
        #expect(!rig.server.requests.contains { $0.plan.headers["Authorization"] == "Bearer SAVED-KEY" })
    }

    @Test func aTemporaryRenewalFailureKeepsTheCredentials() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.responses = [.json("{}", status: 401)]
        for (answer, code) in [(FakeOpenAI.RefreshAnswer.offline, AiErrorCode.network), (.unavailable, .network), (.reject("invalid_client"), .planClient)] {
            rig.server.refreshAnswer = answer
            await expectCode(code) { try await rig.ask() }
            #expect(rig.stored != nil)
        }
    }

    @Test func aRefusedTokenIsRenewedOnceAndTheRequestSentAgain() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.responses = [.json("{\"detail\":\"expired\"}", status: 401), FakeOpenAI.answer("after")]
        #expect(try await rig.ask() == "after")
        rig.server.responses = [.json("{\"detail\":\"no\"}", status: 401)]
        let before = rig.server.requests(to: ChatGPT.responsesURL).count
        await expectCode(.planRefused) { try await rig.ask() }
        #expect(rig.server.requests(to: ChatGPT.responsesURL).count == before + 2)
    }

    @Test func aRotationTheKeychainRefusesIsNotUsed() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        var tokens = try #require(rig.stored)
        tokens.expiresAt = 0
        try rig.store.write(String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self), account: "chatgpt.session")
        rig.store.failWrites = true
        let before = rig.server.requests(to: ChatGPT.responsesURL).count
        await expectError(.storage) { try await rig.session.accessToken() }
        #expect(rig.server.requests(to: ChatGPT.responsesURL).count == before && rig.stored == nil)
    }

    @Test func signingOutRevokesTheRefreshTokenAndRemovesTheRecord() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.keys.set("SAVED-KEY", for: "openai")
        try await rig.ready()
        let refresh = try #require(rig.stored?.refreshToken)
        #expect(try await rig.session.signOut())
        let revoke = try #require(rig.server.requests(to: "https://auth.openai.com/test/revoke").first)
        #expect(revoke.method == .post && revoke.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(formFields(revoke.body) == ["token": refresh, "token_type_hint": "refresh_token", "client_id": "oaiapp_TEST"])
        #expect(rig.stored == nil && rig.keys.key(for: "openai") == "SAVED-KEY")
        // What stays has no token: the next sign-in reuses the registration.
        #expect(rig.session.status == ChatGPTStatus(email: "writer@example.com", registered: true))
        rig.expectNoTokenOutsideTheRecord()
    }

    @Test func signingOutOfflineStillRemovesTheRecordAndSaysSo() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.offline = true
        let before = rig.server.requests(to: ChatGPT.discoveryURL).count
        #expect(try await rig.session.signOut() == false)
        #expect(rig.stored == nil)
        #expect(rig.server.requests(to: ChatGPT.discoveryURL).count == before + 3)
    }

    @Test func signingOutStopsARequestInFlight() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.responses = [StubTransport.Reply(hangs: true)]
        let task = Task { try await rig.ask() }
        while rig.server.requests(to: ChatGPT.responsesURL).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await rig.session.signOut()
        await expectCode(.cancelled) { try await task.value }
    }
}

@Suite struct ChatGPTPlanRequestTests {
    /// The fields of a plan request: the documented ones, none of the unsupported ones.
    static func expectDocumented(_ plan: RequestPlan, token: String) throws {
        #expect(plan.url == "https://api.openai.com/v1/responses" && plan.method == .post)
        #expect(plan.headers["Authorization"] == "Bearer " + token)
        let body = try #require(try JSONValue.parse(plan.body!).objectValue)
        let keys = Set(body.entries.map(\.key))
        #expect(keys.isSubset(of: ["model", "instructions", "input", "reasoning", "store", "stream"]), "\(keys)")
        #expect(keys.isSuperset(of: ["model", "input", "store", "stream"]))
        #expect(body["store"] == .bool(false) && body["stream"] == .bool(true))
        for item in try #require(body["input"]?.arrayValue) {
            let message = try #require(item.objectValue)
            #expect(message["role"]?.stringValue == "user" || message["role"]?.stringValue == "assistant")
            #expect(message["content"]?.stringValue != nil)
        }
    }

    @Test func thePlanUsesTheResponsesRouteOnTheDocumentedOriginWhateverTheProfileAddress() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        var config = rig.profiles.load()
        config.profiles[0].baseUrl = "https://proxy.example.com"
        rig.profiles.save(config)
        #expect(try await rig.ask() == "OK")
        let plan = try #require(rig.server.requests(to: ChatGPT.responsesURL).last)
        try Self.expectDocumented(plan, token: rig.server.accessTokens.last!)
        let body = try #require(try JSONValue.parse(plan.body!).objectValue)
        #expect(body["model"]?.stringValue == "gpt-6.2-sol")
        #expect(body["instructions"]?.stringValue == "SYSTEM")
        #expect(body["reasoning"]?.objectValue?["effort"]?.stringValue == "none")
        #expect(!rig.server.requests.contains { $0.plan.url.contains("proxy.example.com") })
        // The model list: server order, listed ones only.
        #expect(rig.profiles.planModels.map(\.slug) == ["gpt-6.2-sol", "gpt-6.1-sol"])
    }

    @Test func aRefusedReasoningLevelIsDroppedOnceAndRemembered() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        // The adapter drops the field on the refusal that names it.
        rig.server.responses = [
            .json("{\"error\":{\"code\":\"subscription_sharing_unsupported_capability\",\"param\":\"reasoning.effort\"}}", status: 400),
            FakeOpenAI.answer("OK"),
        ]
        #expect(try await rig.ask() == "OK")
        #expect(try await rig.ask() == "OK")
        let bodies = rig.server.requests(to: ChatGPT.responsesURL).map { $0.body! }
        #expect(bodies.map { $0.contains("\"reasoning\"") } == [true, false, false])
    }

    @Test func onlyResponseCompletedIsSuccess() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.responses = [FakeOpenAI.answer("half", completed: false)]
        await expectCode(.truncated) { try await rig.ask() }
        rig.server.responses = [.sse(FakeOpenAI.event("{\"type\":\"response.output_text.delta\",\"delta\":\"a\"}") + "data: {\"type\":\"response.comp")]
        await expectCode(.truncated) { try await rig.ask() }
        rig.server.responses = [.sse(FakeOpenAI.event("{\"type\":\"response.output_text.delta\",\"delta\":\"a\"}") + "data: [DONE]\n\n")]
        await expectCode(.truncated) { try await rig.ask() }
        rig.server.responses = [.sse(FakeOpenAI.event("{\"type\":\"response.incomplete\"}"))]
        await expectCode(.truncated) { try await rig.ask() }
        // A plain JSON answer to a streaming request is not a completion either.
        rig.server.responses = [.json("{\"output_text\":\"a\"}")]
        await expectCode(.truncated) { try await rig.ask() }
        rig.server.responses = [.sse(FakeOpenAI.event("{\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"server_error\",\"message\":\"boom\"}}}"))]
        await expectCode(.unknown) { try await rig.ask() }
    }

    @Test(arguments: [false, true])
    func theUsageLimitPausesAndIsNotRetried(midStream: Bool) async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.responses = [
            midStream
                ? .sse(
                    FakeOpenAI.event("{\"type\":\"response.output_text.delta\",\"delta\":\"a\"}")
                        + FakeOpenAI.event("{\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\",\"message\":\"limit\"}}}"))
                : .json("{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\",\"message\":\"limit\"}}", status: 429)
        ]
        await expectCode(.usageLimit) { try await rig.ask() }
        #expect(rig.service.planLimitReached)
        #expect(rig.server.requests(to: ChatGPT.responsesURL).count == 1)
        #expect(rig.stored != nil)
        rig.server.responses = [FakeOpenAI.answer("OK")]
        _ = try await rig.ask()
        #expect(!rig.service.planLimitReached)
    }

    @Test(arguments: [
        ("subscription_sharing_user_not_eligible", 403, AiErrorCode.planNotEligible, 1),
        ("subscription_sharing_usage_unavailable", 503, .planUnavailable, 3),
        ("subscription_sharing_route_not_supported", 403, .planRefused, 1),
        ("chatpass_v2_scope_not_authorized", 403, .planRefused, 1),
        ("subscription_sharing_unsupported_capability", 400, .invalidRequest, 1),
    ])
    func refusalsAreNamedAndRetriedOnlyWhenTemporary(code: String, status: Int, expected: AiErrorCode, attempts: Int) async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.responses = [.json("{\"error\":{\"code\":\"\(code)\"}}", status: status)]
        await expectCode(expected) { try await rig.ask(.profile) }
        #expect(rig.server.requests(to: ChatGPT.responsesURL).count == attempts)
    }

    @Test func everyAssistantCommandRunsOnThePlanInTheDocumentedShape() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        let service = rig.service
        var config = rig.profiles.load()
        config.profiles[0].reasoning = .high
        rig.profiles.save(config)
        func reply(_ text: String) { rig.server.responses = [FakeOpenAI.answer(text)] }
        reply("{\"suggestions\":[\"glow\"]}")
        _ = try await AssistantTasks.synonyms(word: "light", sceneContext: "INT.", completer: service)
        reply("{\"variants\":[\"a b\",\"c d\",\"e f\"]}")
        _ = try await AssistantTasks.rewrite(input: RewritePromptInput(selection: "x y", elementKind: "action", speaker: nil, tone: .concise, customStyle: ""), completer: service)
        reply("{\"suggestions\":[\"Odile\"]}")
        _ = try await AssistantTasks.names(currentName: "MARA", existingNames: [], sceneContext: "", style: .common, completer: service)
        reply("An answer.")
        _ = try await AssistantTasks.ask(question: "Why?", selection: "x", sceneContext: "", completer: service)
        reply("{\"claims\":[],\"notFound\":true}")
        _ = try await AssistantTasks.universe(question: "Who?", passages: ["[a] b"], completer: service)
        let screenplay = "INT. ROOM - DAY\n\nMARA\nHello.\n"
        let scenes = parseScreenplay(screenplay).scenes.map(SceneView.init)
        reply("{\"items\":[]}")
        _ = try await AssistantTasks.coherence(screenplay: screenplay, scenes: [screenplay], locale: .en, completer: service, now: 1)
        _ = try await AssistantTasks.voice(character: "MARA", scenes: scenes, locale: .en, completer: service, now: 1)
        _ = try await AssistantTasks.repetitions(scenes: scenes, locale: .fr, completer: service, now: 1)
        reply("{\"fields\":{\"role\":\"Keeper\"}}")
        _ = try await AssistantTasks.bibleDraft(entry: BibleDraftSubject(kind: .character, name: "MARA"), scenes: scenes, kindLabel: "character", completer: service)
        reply("{\"facts\":[]}")
        _ = try await AssistantTasks.canonFacts(prompt: "P", projectContext: "", completer: service)
        reply("{\"items\":[{\"text\":\"Why?\",\"citations\":[]}]}")
        _ = try await AssistantTasks.sparring(kind: .questions, prompt: "P", projectContext: "", completer: service)
        let plans = rig.server.requests(to: ChatGPT.responsesURL)
        #expect(plans.count == 11)
        for plan in plans { try Self.expectDocumented(plan, token: rig.server.accessTokens.last!) }
        #expect(plans.allSatisfy { $0.body!.contains("\"instructions\"") })
        #expect(rig.server.requests.map(\.command).contains(AiCommand.canon))
    }

    @Test func aRepairSendsThePreviousReplyAsAnAssistantMessage() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        rig.server.responses = [FakeOpenAI.answer("nonsense"), FakeOpenAI.answer("{\"suggestions\":[\"glow\"]}")]
        #expect(try await AssistantTasks.synonyms(word: "light", sceneContext: "", completer: rig.service) == ["glow"])
        let last = try #require(rig.server.requests(to: ChatGPT.responsesURL).last)
        try Self.expectDocumented(last, token: rig.server.accessTokens.last!)
        #expect(last.body!.contains("{\"role\":\"assistant\",\"content\":\"nonsense\"}"))
    }

    @Test func theKeyPathIsUnchangedAndSwitchingNeverLosesTheKey() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.keys.set("SAVED-KEY", for: "openai")
        #expect(rig.service.openAIAccess == .key && rig.service.isReady)
        #expect(try await rig.ask() == "from the key")
        let first = try #require(rig.server.requests.last?.plan)
        #expect(first.url == "https://api.openai.com/v1/chat/completions" && first.headers["Authorization"] == "Bearer SAVED-KEY")
        #expect(first.body!.contains("\"temperature\"") && first.body!.contains("\"max_tokens\""))
        let model = rig.service.activeProfile.model
        try await rig.ready()
        #expect(rig.service.activeProfile.model == "gpt-6.2-sol")
        #expect(try await rig.ask() == "OK")
        rig.profiles.openAIAccess = .key
        #expect(rig.service.activeProfile.model == model)
        #expect(try await rig.ask() == "from the key")
        #expect(rig.keys.key(for: "openai") == "SAVED-KEY")
        // Signed out with nothing chosen: the stored key is not used until the author says so.
        rig.profiles.openAIAccess = OpenAIAccess.none
        let sent = rig.server.requests.count
        await expectCode(.openAINotSetUp) { try await rig.ask() }
        #expect(rig.server.requests.count == sent)
    }

    @Test func eachCredentialGoesToItsOwnDocumentedOriginOnly() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.server.expiresIn = 0
        try await rig.ready()
        rig.server.expiresIn = 3_600
        _ = try await rig.ask()
        try await rig.session.signOut()
        for (plan, command) in rig.server.requests {
            let url = try #require(URL(string: plan.url))
            #expect(url.scheme == "https" && ["auth.openai.com", "api.openai.com"].contains(url.host!), "\(plan.url)")
            #expect(!command.isEmpty)
            let text = plan.url + (plan.body ?? "") + plan.headers.values.joined()
            if rig.server.accessTokens.contains(where: text.contains) { #expect(url.host == "api.openai.com") }
            if rig.server.refreshTokens.contains(where: text.contains) {
                #expect(url.host == "auth.openai.com" && plan.method == .post)
                #expect(!rig.server.refreshTokens.contains(where: plan.url.contains))
            }
        }
        rig.expectNoTokenOutsideTheRecord()
    }

    @Test func speechNeverGetsTheChatGPTToken() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        let speech = SpeechSettingsStore(defaults: UserDefaults(suiteName: rig.suite)!)
        for provider in SpeechProvider.allCases {
            var settings = SpeechSettings()
            settings.provider = provider
            settings.localAddress = "https://api.openai.com"
            #expect(speech.key(for: provider, settings: settings, helpers: rig.profiles.load(), keys: rig.keys) == nil)
        }
        #expect(rig.keys.key(for: "openai") == nil)
    }

    @Test func nothingIsSentByReadingTheState() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        rig.server.expiresIn = 0
        try await rig.ready()
        let sent = rig.server.requests.count
        _ = (rig.session.status, rig.service.isReady, rig.service.activeProfile, rig.service.usesChatGPTPlan, rig.service.planModel)
        #expect(rig.server.requests.count == sent)
    }

    @Test func errorsNeverCarryAToken() async throws {
        let rig = Rig()
        defer { rig.cleanup() }
        try await rig.ready()
        var texts: [String] = []
        for reply in [
            StubTransport.Reply.json("{\"detail\":\"denied\"}", status: 403), .json("{}", status: 500),
            .json("{\"error\":{\"code\":\"x\",\"message\":\"m\"}}", status: 400),
        ] {
            rig.server.responses = [reply]
            do { _ = try await rig.ask() } catch { texts.append("\(error)") }
        }
        #expect(texts.count == 3)
        rig.expectNoTokenOutsideTheRecord(texts)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Bool] = []
    func add(_ v: Bool) { lock.withLock { list.append(v) } }
    var values: [Bool] { lock.withLock { list } }
}
