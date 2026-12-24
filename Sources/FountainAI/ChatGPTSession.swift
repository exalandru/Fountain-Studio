import FountainCore
import Foundation

// The one ChatGPT account of this Mac: sign-in, the Keychain records, renewal and sign-out. Every request goes
// through the app's transport (no redirect followed) to auth.openai.com or api.openai.com. Nothing here runs by
// itself: each entry point is called for an author action.

/// What the interface shows. Read from the Keychain; reading it sends nothing.
public struct ChatGPTStatus: Equatable, Sendable {
    public var signedIn = false
    public var planEnabled = false
    public var email: String?
    /// A registration is kept from an earlier sign-in (the next one reuses it).
    public var registered = false
    public init(signedIn: Bool = false, planEnabled: Bool = false, email: String? = nil, registered: Bool = false) {
        self.signedIn = signedIn
        self.planEnabled = planEnabled
        self.email = email
        self.registered = registered
    }
}

public actor ChatGPTSession {
    static let tokensAccount = "chatgpt.session"
    static let registrationAccount = "chatgpt.registration"
    /// Renewed this long before it expires.
    static let renewalMargin: TimeInterval = 60

    private let transport: any AiTransport
    private let store: any KeyStore
    private let now: @Sendable () -> Date
    private let retryDelay: Duration
    private var renewal: Task<String, Error>?
    private var attempt: Task<Bool, Error>?
    private var leaving = false
    private var running: [UUID: @Sendable () -> Void] = [:]

    public init(
        transport: any AiTransport, store: any KeyStore, now: @escaping @Sendable () -> Date = { Date() },
        retryDelay: Duration = .seconds(1)
    ) {
        self.transport = transport
        self.store = store
        self.now = now
        self.retryDelay = retryDelay
    }

    // MARK: Records

    /// Nil: there is no such record. A Keychain that cannot be read is not an empty one.
    private nonisolated func read<T: Decodable>(_ type: T.Type, _ account: String) throws -> T? {
        let stored: String?
        do { stored = try store.read(account: account) } catch { throw ChatGPTError.storage }
        return stored.flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    private func write<T: Encodable>(_ value: T, _ account: String) throws {
        do {
            try store.write(String(decoding: try JSONEncoder().encode(value), as: UTF8.self), account: account)
        } catch { throw ChatGPTError.storage }
    }

    public nonisolated var status: ChatGPTStatus {
        let registration = try? read(ChatGPTRegistration.self, Self.registrationAccount)
        let tokens = try? read(ChatGPTTokens.self, Self.tokensAccount)
        return ChatGPTStatus(
            signedIn: tokens != nil, planEnabled: tokens?.planEnabled ?? false, email: tokens?.email ?? registration?.email,
            registered: registration?.clientID != nil)
    }

    /// The host ID is chosen and stored before the first sign-in.
    private func registration() throws -> ChatGPTRegistration {
        if let stored = try read(ChatGPTRegistration.self, Self.registrationAccount) { return stored }
        let new = ChatGPTRegistration(hostID: "urn:uuid:" + UUID().uuidString.lowercased())
        try write(new, Self.registrationAccount)
        return new
    }

    /// Drops the registration kept for the previous account (the host keeps its ID): the next sign-in registers anew.
    public func forgetAccount() throws {
        guard try read(ChatGPTTokens.self, Self.tokensAccount) == nil,
            let old = try read(ChatGPTRegistration.self, Self.registrationAccount)
        else { return }
        try write(ChatGPTRegistration(hostID: old.hostID), Self.registrationAccount)
    }

    // MARK: Requests

    private func send(_ plan: RequestPlan, command: String, deadlineMs: Int = 30_000) async throws -> (status: Int, json: JSONValue?) {
        let limits = RequestLimits(timeoutMs: deadlineMs)
        let guardian = RequestGuard(limits: limits)
        let transport = self.transport
        let work = Task { () -> (Int, String) in
            let response = try await transport.send(plan, command: command)
            return (response.status, try await readResponseText(response, guardian, limits))
        }
        guardian.attach { work.cancel() }
        defer { guardian.dispose() }
        do {
            let (status, text) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            return (status, try? JSONValue.parse(text))
        } catch {
            if Task.isCancelled { throw ChatGPTError.cancelled }
            throw ChatGPTError.network
        }
    }

    private func form(_ url: String, _ fields: [(String, String)], command: String) async throws -> (status: Int, json: JSONValue?) {
        try await send(
            RequestPlan(
                method: .post, url: url, headers: ["Accept": "application/json", "Content-Type": "application/x-www-form-urlencoded"],
                body: urlEncoded(fields)), command: command)
    }

    private func get(_ url: String, bearer: String? = nil, command: String) async throws -> (status: Int, json: JSONValue?) {
        var headers = ["Accept": "application/json"]
        if let bearer { headers["Authorization"] = "Bearer " + bearer }
        return try await send(RequestPlan(method: .get, url: url, headers: headers), command: command)
    }

    /// The machine-readable code of an OAuth or API error body. The body's text is never used.
    private static func errorCode(_ json: JSONValue?) -> String? {
        let root = json?.objectValue
        return root?["error"]?.stringValue ?? root?["error"]?.objectValue?["code"]?.stringValue ?? root?["code"]?.stringValue
    }

    // MARK: Sign-in

    /// One attempt: listener, browser, code exchange, ID token validation, Keychain. A new attempt cancels the one
    /// before. Returns whether the plan may be used. Nothing is stored when anything fails to verify.
    @discardableResult
    public func signIn(
        pages: CallbackPages, timeout: Duration = .seconds(300), openBrowser: @escaping @Sendable (URL) async -> Bool
    ) async throws -> Bool {
        attempt?.cancel()
        guard !leaving else { throw ChatGPTError.cancelled }
        let task = Task { try await perform(pages: pages, timeout: timeout, openBrowser: openBrowser) }
        attempt = task
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    public func cancelSignIn() { attempt?.cancel() }

    private func perform(pages: CallbackPages, timeout: Duration, openBrowser: @Sendable (URL) async -> Bool) async throws -> Bool {
        var registration = try registration()
        let current = try read(ChatGPTTokens.self, Self.tokensAccount)
        let state = try secureRandomToken(), nonce = try secureRandomToken(), verifier = try secureRandomToken()
        let listener = try LoopbackListener()
        defer { listener.stop() }
        let redirect = listener.redirectURI

        var query: [(String, String)] = []
        if let client = registration.clientID {
            query.append(("client_id", client))
            if let hint = current?.idToken { query.append(("id_token_hint", hint)) }
            if let email = registration.email { query.append(("login_hint", email)) }
            // Signed in, plan declined earlier, and the author now asks for it: consent is asked again.
            if let current, !current.planEnabled { query.append(("prompt", "consent")) }
        } else {
            query.append(("client_id", ChatGPT.registrationClientID))
            query.append(("agent_name_hint", ChatGPT.appName))
        }
        query += [
            ("ext_agent_host_id", registration.hostID), ("response_type", "code"), ("redirect_uri", redirect), ("scope", ChatGPT.scopes),
            ("resource", ChatGPT.apiBase), ("state", state), ("nonce", nonce), ("code_challenge_method", "S256"),
            ("code_challenge", pkceChallenge(verifier)),
        ]
        guard let url = URL(string: ChatGPT.authorizeURL + "?" + urlEncoded(query)) else { throw ChatGPTError.refused }
        try Task.checkCancellation()
        // The socket already listens (the backlog holds an early answer).
        async let answer = listener.callback(state: state, pages: pages, timeout: timeout)
        guard await openBrowser(url) else {
            listener.stop()
            _ = try? await answer
            throw ChatGPTError.browser
        }
        let callback = try await answer

        if let error = callback["error"] { throw error == "access_denied" ? ChatGPTError.denied : .refused }
        guard let code = callback["code"] else { throw ChatGPTError.refused }
        let returned = callback["client_id"]
        let clientID: String
        if let saved = registration.clientID {
            guard returned == nil || returned == saved else { throw ChatGPTError.incomplete }
            clientID = saved
        } else {
            guard let returned, !returned.isEmpty, returned != ChatGPT.registrationClientID else { throw ChatGPTError.incomplete }
            clientID = returned
        }

        let (status, json) = try await form(
            ChatGPT.tokenURL,
            [
                ("grant_type", "authorization_code"), ("client_id", clientID), ("code", code), ("code_verifier", verifier),
                ("redirect_uri", redirect), ("resource", ChatGPT.apiBase),
            ], command: ChatGPT.Command.signIn)
        guard status == 200, let body = json?.objectValue else {
            if Self.errorCode(json) == "invalid_client", registration.clientID != nil { throw ChatGPTError.clientRejected }
            // The code is spent; the issued client ID is kept for the next attempt.
            if Self.errorCode(json) == "invalid_grant", registration.clientID == nil {
                registration.clientID = clientID
                try write(registration, Self.registrationAccount)
            }
            throw ChatGPTError.exchangeFailed
        }
        guard let idToken = body["id_token"]?.stringValue, let access = body["access_token"]?.stringValue, !access.isEmpty,
            body["token_type"]?.stringValue.map({ $0.lowercased() == "bearer" }) ?? true
        else { throw ChatGPTError.exchangeFailed }

        let keys = try await get(ChatGPT.jwksURL, command: ChatGPT.Command.signIn)
        guard keys.status == 200, let jwks = keys.json else { throw ChatGPTError.network }
        let identity = try IDTokenVerifier.verify(idToken, jwks: jwks, clientID: clientID, nonce: nonce, now: now())
        if let subject = registration.subject, subject != identity.subject { throw ChatGPTError.otherAccount }
        try Task.checkCancellation()

        let tokens = ChatGPTTokens(
            clientID: clientID, subject: identity.subject, email: identity.email, idToken: idToken, accessToken: access,
            refreshToken: body["refresh_token"]?.stringValue,
            expiresAt: now().timeIntervalSince1970 + (body["expires_in"]?.numberValue ?? 3_600),
            scopes: (body["scope"]?.stringValue ?? "").split(separator: " ").map(String.init))
        registration.clientID = clientID
        registration.subject = identity.subject
        registration.email = identity.email
        try write(registration, Self.registrationAccount)
        try write(tokens, Self.tokensAccount)
        return tokens.planEnabled
    }

    // MARK: Access token

    /// The token of the next plan request, renewed when it is about to expire. `stale`: a token the API just
    /// refused; it is not handed out again.
    func accessToken(stale: String? = nil) async throws -> String {
        if let renewal { return try await renewal.value }
        guard !leaving, let tokens = try read(ChatGPTTokens.self, Self.tokensAccount) else { throw ChatGPTError.signedOut }
        guard tokens.planEnabled else { throw ChatGPTError.planNotEnabled }
        if tokens.accessToken != stale, tokens.expiresAt - Self.renewalMargin > now().timeIntervalSince1970 { return tokens.accessToken }
        // No suspension since the check above: concurrent callers all wait for this one.
        let task = Task { try await renew(tokens) }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    private static let unusable: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated",
        "refresh_token_reused",
    ]

    private func renew(_ tokens: ChatGPTTokens) async throws -> String {
        guard let refresh = tokens.refreshToken else { throw end() }
        let (status, json) = try await form(
            ChatGPT.tokenURL,
            [("grant_type", "refresh_token"), ("client_id", tokens.clientID), ("refresh_token", refresh), ("resource", ChatGPT.apiBase)],
            command: ChatGPT.Command.refresh)
        if status != 200 {
            if Self.errorCode(json) == "invalid_client" { throw ChatGPTError.clientRejected }
            guard let code = Self.errorCode(json), Self.unusable.contains(code) else { throw ChatGPTError.network }
            // Another copy of the app may have renewed in the meantime: then its token is the good one.
            if let other = try read(ChatGPTTokens.self, Self.tokensAccount), other.refreshToken != refresh { return other.accessToken }
            throw end()
        }
        guard let body = json?.objectValue, let access = body["access_token"]?.stringValue, !access.isEmpty,
            let replacement = body["refresh_token"]?.stringValue, !replacement.isEmpty
        else { throw ChatGPTError.network }
        var next = tokens
        next.accessToken = access
        next.refreshToken = replacement
        next.expiresAt = now().timeIntervalSince1970 + (body["expires_in"]?.numberValue ?? 3_600)
        if let scope = body["scope"]?.stringValue { next.scopes = scope.split(separator: " ").map(String.init) }
        // Stored only over the session that asked: a sign-out or a sign-in (here or in another copy of the app) while
        // OpenAI answered wins. The window left between this read and the write would need a lock across processes.
        let stored: ChatGPTTokens?
        do { stored = try read(ChatGPTTokens.self, Self.tokensAccount) } catch {
            _ = await revoke(replacement, clientID: tokens.clientID)
            throw ChatGPTError.storage
        }
        guard let stored else {
            // Signed out: the tokens just issued are not left usable.
            _ = await revoke(replacement, clientID: tokens.clientID)
            throw ChatGPTError.signedOut
        }
        guard stored.refreshToken == refresh else {
            // Another session: it is the one to use. Revoking here could end it too.
            guard stored.planEnabled else { throw ChatGPTError.planNotEnabled }
            return stored.accessToken
        }
        do {
            // Stored before anything uses it: the old refresh token is spent.
            try write(next, Self.tokensAccount)
        } catch {
            try? store.delete(account: Self.tokensAccount)
            throw ChatGPTError.storage
        }
        guard next.planEnabled else { throw ChatGPTError.planNotEnabled }
        return access
    }

    /// Clears the token record (the registration stays). An API key is another record and is not touched.
    private func end() -> ChatGPTError {
        try? store.delete(account: Self.tokensAccount)
        return .sessionEnded
    }

    // MARK: Models

    /// The models of the signed-in account, in the server's order, those meant to be listed.
    public func models() async throws -> [ChatGPTModel] {
        var token = try await accessToken()
        var answer = try await get(ChatGPT.modelsURL, bearer: token, command: ChatGPT.Command.models)
        if answer.status == 401 {
            token = try await accessToken(stale: token)
            answer = try await get(ChatGPT.modelsURL, bearer: token, command: ChatGPT.Command.models)
        }
        guard answer.status == 200, let list = answer.json?.objectValue?["models"]?.arrayValue else { throw ChatGPTError.network }
        return list.compactMap(\.objectValue).compactMap { model in
            guard model["visibility"]?.stringValue == "list", let slug = model["slug"]?.stringValue, !slug.isEmpty else { return nil }
            return ChatGPTModel(slug: slug, name: model["display_name"]?.stringValue ?? slug)
        }
    }

    // MARK: Running requests and sign-out

    /// Plan requests in flight, so that signing out stops them.
    func track(_ cancel: @escaping @Sendable () -> Void) throws -> UUID {
        guard !leaving else { throw ChatGPTError.signedOut }
        let id = UUID()
        running[id] = cancel
        return id
    }

    func untrack(_ id: UUID) { running[id] = nil }

    /// Stops the requests, revokes the refresh token, and removes the token record whatever happens. Returns false
    /// when the revocation could not be confirmed; throws `storage` when the Keychain refuses to remove the record.
    @discardableResult
    public func signOut() async throws -> Bool {
        leaving = true
        defer { leaving = false }
        attempt?.cancel()
        for cancel in running.values { cancel() }
        running = [:]
        // A renewal in flight finishes first: the token to revoke is the latest one.
        _ = await renewal?.result
        var confirmed = true
        do {
            if let tokens = try read(ChatGPTTokens.self, Self.tokensAccount), let refresh = tokens.refreshToken {
                confirmed = await revokeWithRetries(refresh, clientID: tokens.clientID)
            }
        } catch { confirmed = false }
        do { try store.delete(account: Self.tokensAccount) } catch { throw ChatGPTError.storage }
        return confirmed
    }

    private func revokeWithRetries(_ refresh: String, clientID: String) async -> Bool {
        for retry in 0..<3 {
            if retry > 0 { try? await Task.sleep(for: retryDelay * (1 << (retry - 1))) }
            if let confirmed = await revoke(refresh, clientID: clientID) { return confirmed }
        }
        return false
    }

    /// Nil: worth trying again (network, 5xx).
    private func revoke(_ refresh: String, clientID: String) async -> Bool? {
        guard let discovery = try? await get(ChatGPT.discoveryURL, command: ChatGPT.Command.signOut) else { return nil }
        if discovery.status >= 500 { return nil }
        guard let endpoint = discovery.json?.objectValue?["revocation_endpoint"]?.stringValue,
            sameAiEndpointOrigin(endpoint, ChatGPT.issuer), endpoint.hasPrefix("https://")
        else { return false }
        guard let answer = try? await form(
            endpoint, [("token", refresh), ("token_type_hint", "refresh_token"), ("client_id", clientID)], command: ChatGPT.Command.signOut)
        else { return nil }
        return answer.status >= 500 ? nil : answer.status == 200
    }
}

/// A model of the signed-in account.
public struct ChatGPTModel: Equatable, Sendable, Codable {
    public var slug: String
    public var name: String
    public init(slug: String, name: String) {
        self.slug = slug
        self.name = name
    }
}
