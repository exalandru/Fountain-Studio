import FountainCore
import Foundation

// The client: sends an adapter's request through a transport, degrades optional fields an endpoint refuses,
// reads the stream under the guard and reports what happened (src/main/ai/proxy.ts).

public enum AiEvent: Sendable, Equatable {
    /// The model started reasoning (reported once).
    case reasoning
    case chunk(String)
    /// A task starts a second request to repair a malformed answer: what was streamed so far is void.
    case restart
}

public struct ChatOutcome: Sendable, Equatable {
    public var text: String
    /// Reasoning was asked for in the request that finally answered.
    public var reasoningUsed: Bool
}

public struct ConnectionTestResult: Sendable, Equatable {
    public var latencyMs: Int
    public var model: String
}

public final class AiClient: @unchecked Sendable {
    private let transport: any AiTransport
    private let limitOverrides: (RequestLimits) -> RequestLimits
    private let lock = NSLock()
    /// Optional fields an endpoint has been seen to reject, per (provider, URL, model), for the session.
    private var supported: [String: ProviderCapabilities] = [:]

    /// A degraded retry only ever drops fields, so four attempts exhaust the ladder.
    static let maxAttempts = 4

    public init(transport: any AiTransport, limits: @escaping @Sendable (RequestLimits) -> RequestLimits = { $0 }) {
        self.transport = transport
        self.limitOverrides = limits
    }

    // MARK: Capabilities memo

    private func key(_ p: ConnectionProfile) -> String { "\(p.provider.rawValue)|\(p.baseUrl)|\(p.model)" }

    /// The plan's route refuses other fields than the key's one: each has its own memo.
    private func memoKey(_ p: ConnectionProfile, _ adapter: any ProviderAdapter) -> String {
        adapter.requiresCompletion ? "plan|" + key(p) : key(p)
    }

    func knownSupport(_ p: ConnectionProfile, memo: String? = nil) -> ProviderCapabilities {
        lock.lock(); defer { lock.unlock() }
        return supported[memo ?? key(p)] ?? .all
    }

    private func remember(_ memo: String, before: ProviderCapabilities, after: ProviderCapabilities) {
        lock.lock(); defer { lock.unlock() }
        var next = supported[memo] ?? .all
        if before.reasoning && !after.reasoning { next.reasoning = false }
        if before.gradedReasoning && !after.gradedReasoning { next.gradedReasoning = false }
        if before.disableReasoning && !after.disableReasoning { next.disableReasoning = false }
        if before.temperature && !after.temperature { next.temperature = false }
        supported[memo] = next
    }

    /// What this request would ideally use, narrowed by what the endpoint already refused. Switching reasoning off
    /// asks for it to be off rather than saying nothing: a local model that reasons by default would otherwise
    /// keep reasoning through the whole deadline while the setting claims it is disabled.
    func effectiveCapabilities(_ p: ConnectionProfile, _ request: ChatRequest? = nil, memo: String? = nil) -> ProviderCapabilities {
        let support = knownSupport(p, memo: memo)
        let wants = request?.reasoning == .disabled ? false : p.reasoningEnabled
        return ProviderCapabilities(
            reasoning: wants && support.reasoning, gradedReasoning: wants && p.reasoningEffort != .auto && support.gradedReasoning,
            disableReasoning: !wants && support.disableReasoning, temperature: support.temperature)
    }

    // MARK: Exchange plumbing

    private func guarded<T: Sendable>(_ profile: ConnectionProfile, mayReason: Bool = false, _ body: @escaping @Sendable (RequestGuard, RequestLimits) async throws -> T) async throws -> T {
        let idle = mayReason ? min(RequestLimits.reasoningIdleCapMs, max(1, profile.timeoutMs)) : nil
        let limits = limitOverrides(RequestLimits(timeoutMs: profile.timeoutMs, idleMs: idle))
        let guardian = RequestGuard(limits: limits)
        let task = Task { try await body(guardian, limits) }
        guardian.attach { task.cancel() }
        defer { guardian.dispose() }
        return try await withTaskCancellationHandler {
            do { return try await task.value } catch {
                if let f = guardian.failure { throw f }
                throw error
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func fetch(_ plan: RequestPlan, command: String) async throws -> TransportResponse {
        try await transport.send(plan, command: command)
    }

    private func errorBody(_ response: TransportResponse, _ guardian: RequestGuard, _ timeoutMs: Int) async throws -> String {
        let limits = RequestLimits(timeoutMs: timeoutMs, maxResponseBytes: 20_000, maxContentChars: 20_000)
        return String(try await readResponseText(response, guardian, limits, countTowardContent: false).prefix(20_000))
    }

    /// Sends a request and, on a parameter rejection (400 / 422), asks the adapter which optional field to drop.
    private func sendWithDegradation(
        _ adapter: any ProviderAdapter, _ profile: ConnectionProfile, command: String, initial: ProviderCapabilities,
        guardian: RequestGuard, build: (ProviderCapabilities) -> RequestPlan
    ) async throws -> (response: TransportResponse, capabilities: ProviderCapabilities) {
        var caps = initial
        var attempt = 1
        while true {
            try guardian.throwIfAborted()
            let response = try await fetch(build(caps), command: command)
            guardian.noteNetworkProgress(0)
            try guardian.throwIfAborted()
            let ok = (200..<300).contains(response.status)
            if ok || !(response.status == 400 || response.status == 422) || attempt >= Self.maxAttempts { return (response, caps) }
            let body = try await errorBody(response, guardian, profile.timeoutMs)
            guard let next = adapter.degrade(caps, status: response.status, body: body) else { throw HttpError(status: response.status, body: body) }
            remember(memoKey(profile, adapter), before: caps, after: next)
            caps = next
            attempt += 1
        }
    }

    // MARK: Operations

    /// The models the endpoint lists. `command` names the author action (I7).
    public func listModels(profile: ConnectionProfile, apiKey: String, command: String = "ai.listModels") async throws -> [String] {
        do {
            return try await guarded(profile) { [self] guardian, limits in
                let adapter = providerAdapter(profile.provider)
                let response = try await fetch(adapter.modelsRequest(profile, apiKey: apiKey), command: command)
                guardian.noteNetworkProgress(0)
                if !(200..<300).contains(response.status) { throw HttpError(status: response.status, body: try await errorBody(response, guardian, profile.timeoutMs)) }
                let text = try await readResponseText(response, guardian, limits)
                return adapter.parseModels(try JSONValue.parse(text))
            }
        } catch { throw AiClient.classify(error) }
    }

    /// « Test connection »: one non-streaming round trip.
    public func testConnection(profile: ConnectionProfile, apiKey: String, command: String = "ai.testConnection") async throws -> ConnectionTestResult {
        do {
            return try await guarded(profile) { [self] guardian, limits in
                let adapter = providerAdapter(profile.provider)
                let started = ContinuousClock.now
                let (response, _) = try await sendWithDegradation(
                    adapter, profile, command: command, initial: effectiveCapabilities(profile), guardian: guardian,
                    build: { adapter.probeRequest(profile, apiKey: apiKey, $0) })
                if !(200..<300).contains(response.status) { throw HttpError(status: response.status, body: try await errorBody(response, guardian, profile.timeoutMs)) }
                let text = try await readResponseText(response, guardian, limits)
                let elapsed = ContinuousClock.now - started
                let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
                return ConnectionTestResult(latencyMs: max(0, ms), model: adapter.parseProbe(try JSONValue.parse(text), fallbackModel: profile.model))
            }
        } catch { throw AiClient.classify(error) }
    }

    /// One streamed chat. `onEvent` receives the reasoning signal (once) and every text chunk, in order; the
    /// returned text is their concatenation. Cancelling the calling task cancels the request.
    public func chat(
        profile: ConnectionProfile, apiKey: String, request: ChatRequest, command: String,
        onEvent: @escaping @Sendable (AiEvent) -> Void = { _ in }
    ) async throws -> ChatOutcome {
        try await exchange(providerAdapter(profile.provider), profile, apiKey: apiKey, request: request, command: command, onEvent: onEvent)
    }

    /// The same, on the ChatGPT plan: the access token, the Responses route, success on `response.completed` only.
    /// Throws `PlanTokenRefused` when the token is not accepted.
    func planChat(
        profile: ConnectionProfile, accessToken: String, request: ChatRequest, command: String,
        onEvent: @escaping @Sendable (AiEvent) -> Void
    ) async throws -> ChatOutcome {
        try await exchange(ChatGPTPlanAdapter(), profile, apiKey: accessToken, request: request, command: command, onEvent: onEvent)
    }

    private func exchange(
        _ adapter: any ProviderAdapter, _ profile: ConnectionProfile, apiKey: String, request: ChatRequest, command: String,
        onEvent: @escaping @Sendable (AiEvent) -> Void
    ) async throws -> ChatOutcome {
        do {
            // On the plan a model may reason even when asked not to (a refused level is left out).
            let mayReason = adapter.requiresCompletion || effectiveCapabilities(profile, request).reasoning
            return try await guarded(profile, mayReason: mayReason) { [self] guardian, limits in
                let memo = memoKey(profile, adapter)
                let plan = adapter.requiresCompletion
                let (response, caps) = try await sendWithDegradation(
                    adapter, profile, command: command, initial: effectiveCapabilities(profile, request, memo: memo), guardian: guardian,
                    build: { adapter.chatRequest(profile, apiKey: apiKey, request, $0) })
                if !(200..<300).contains(response.status) {
                    let body = try await errorBody(response, guardian, profile.timeoutMs)
                    if plan { throw planError(status: response.status, body: body, headers: response.headers) }
                    throw HttpError(status: response.status, body: body)
                }
                let collected = Collector()
                let stream = try await readProviderStream(
                    response, framing: adapter.framing, parseFrame: { adapter.parseFrame($0) },
                    onChunk: { collected.append($0); onEvent(.chunk($0)) }, onReasoning: { onEvent(.reasoning) },
                    guardian: guardian, limits: limits)
                // A cancelled stream just ends: that is a cancellation, not a cut or a whole answer.
                try guardian.throwIfAborted()
                if let e = stream.error {
                    if plan {
                        throw planError(
                            status: nil, code: stream.errorCode, param: nil, detail: String(e.prefix(200)),
                            requestID: response.headers["x-request-id"])
                    }
                    throw AiError(.unknown, e)
                }
                if plan && !stream.completed { throw AiError(.truncated) }
                if !stream.contentReceived {
                    throw AiError(
                        .emptyResponse,
                        stream.reasoningReceived
                            ? "The model used its generation budget for reasoning without producing a final answer. Increase max_tokens and try again."
                            : "The endpoint completed the request without returning any text.")
                }
                return ChatOutcome(text: collected.text, reasoningUsed: caps.reasoning)
            }
        } catch let refused as PlanTokenRefused {
            throw refused
        } catch { throw AiClient.classify(error) }
    }

    // MARK: Errors (classifyError)

    /// Maps whatever went wrong to an `AiError`. Idempotent on an `AiError`.
    public static func classify(_ error: Error) -> AiError {
        if let e = error as? AiError { return e }
        if error is PlanTokenRefused { return AiError(.planRefused, "HTTP 401") }
        if let account = error as? ChatGPTError {
            switch account {
            case .signedOut, .sessionEnded: return AiError(.planSignIn)
            case .planNotEnabled: return AiError(.planNotEnabled)
            case .clientRejected: return AiError(.planClient)
            case .cancelled: return AiError(.cancelled, "The request was cancelled.")
            case .network: return AiError(.network, "The endpoint could not be reached.")
            default: return AiError(.unknown)
            }
        }
        if let g = error as? GuardFailure { return AiError(g.code, g.message) }
        if let o = error as? AiOriginError { return AiError(.unauthorized, o.message) }
        if let h = error as? HttpError {
            let lower = h.body.lowercased()
            if h.status == 401 || h.status == 403 { return AiError(.unauthorized, "The API key was refused by the endpoint.") }
            // 529 is Anthropic's overload status; both mean « come back shortly ».
            if h.status == 429 || h.status == 529 { return AiError(.rateLimit, "The endpoint rate limit was reached.") }
            if lower.contains("context") && (lower.contains("length") || lower.contains("window") || lower.contains("token")) {
                return AiError(.contextLength, "The attached context is too long for this model.")
            }
            if h.status == 400 || h.status == 422 { return AiError(.invalidRequest, h.body.isEmpty ? "The endpoint rejected the request." : h.body) }
            return AiError(.unknown, h.body.isEmpty ? "The endpoint returned HTTP \(h.status)." : h.body)
        }
        if error is CancellationError { return AiError(.cancelled, "The request was cancelled.") }
        if let u = error as? URLError {
            if u.code == .cancelled { return AiError(.cancelled, "The request was cancelled.") }
            if u.code == .timedOut { return AiError(.timeout, "The endpoint did not answer before the timeout.") }
            return AiError(.network, "The endpoint could not be reached.")
        }
        if error is JSONValue.ParseError { return AiError(.unknown, "The endpoint answered with something that is not JSON.") }
        return AiError(.unknown, String(describing: type(of: error)))
    }
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    func append(_ s: String) { lock.lock(); value += s; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return value }
}

/// M4: a stored key only leaves for the origin it was saved against.
public struct AiOriginError: Error, Equatable, Sendable {
    public var message = "Stored API key cannot be used with a different endpoint origin. Re-enter the key."
}

/// `authorizeAiNetworkProfile`: an explicit non-empty key may be tried against any endpoint the author typed;
/// the stored key only against the stored profile's origin.
public func authorizeAiProfile(requested: ConnectionProfile, stored: ConnectionProfile?, storedKey: String?, keyOverride: String?) throws -> String {
    if let keyOverride, !keyOverride.isEmpty { return keyOverride }
    guard let stored else { return storedKey ?? "" }
    guard sameAiEndpointOrigin(stored.baseUrl, requested.baseUrl) else { throw AiOriginError() }
    return storedKey ?? ""
}
