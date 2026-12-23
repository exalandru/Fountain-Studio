import FountainCore
import Foundation

// Provider adapters (src/shared/ai/providers/*). An adapter DESCRIBES an HTTP request and PARSES stream
// frames; it never performs I/O (the client does). Wire formats are the TypeScript ones, proven against
// the goldens `native/scripts/oracle-ai-wire.ts` (tag `electron-final`) writes from the TypeScript adapters themselves.

public struct ChatMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var content: String
    public init(_ role: Role, _ content: String) {
        self.role = role
        self.content = content
    }
}

/// `AiChatRequest`.
public struct ChatRequest: Sendable, Equatable {
    public enum Reasoning: Sendable { case profile, disabled }
    public var requestId: String
    public var mode: AiChatMode
    public var systemPrompt: String
    public var messages: [ChatMessage]
    public var temperature: Double?
    public var reasoning: Reasoning

    public init(
        requestId: String = UUID().uuidString, mode: AiChatMode, systemPrompt: String, messages: [ChatMessage],
        temperature: Double? = nil, reasoning: Reasoning = .profile
    ) {
        self.requestId = requestId
        self.mode = mode
        self.systemPrompt = systemPrompt
        self.messages = messages
        self.temperature = temperature
        self.reasoning = reasoning
    }
}

/// An HTTP request as an adapter describes it.
public struct RequestPlan: Sendable, Equatable {
    public enum Method: String, Sendable { case get = "GET", post = "POST" }
    public var method: Method
    public var url: String
    public var headers: [String: String]
    public var body: String?

    public init(method: Method, url: String, headers: [String: String], body: String? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

/// Optional request fields still believed to be accepted by an endpoint.
public struct ProviderCapabilities: Sendable, Equatable {
    public var reasoning: Bool
    public var gradedReasoning: Bool
    public var disableReasoning: Bool
    public var temperature: Bool
    public init(reasoning: Bool, gradedReasoning: Bool, disableReasoning: Bool, temperature: Bool) {
        self.reasoning = reasoning
        self.gradedReasoning = gradedReasoning
        self.disableReasoning = disableReasoning
        self.temperature = temperature
    }
    public static let all = ProviderCapabilities(reasoning: true, gradedReasoning: true, disableReasoning: true, temperature: true)
}

public struct StreamFrame: Sendable, Equatable {
    public var content = ""
    public var reasoning = false
    public var error: String?
    /// The provider's machine-readable code of `error`.
    public var errorCode: String?
    /// The provider's event saying the answer is whole.
    public var completed = false
    public init(content: String = "", reasoning: Bool = false, error: String? = nil, errorCode: String? = nil, completed: Bool = false) {
        self.content = content
        self.reasoning = reasoning
        self.error = error
        self.errorCode = errorCode
        self.completed = completed
    }
    static let empty = StreamFrame()
}

public enum Framing: Sendable { case sse, ndjson }

public protocol ProviderAdapter: Sendable {
    var kind: ProviderKind { get }
    var apiKeyRequired: Bool { get }
    var framing: Framing { get }
    /// The answer counts only when a frame said it was completed (a cut stream is an error).
    var requiresCompletion: Bool { get }
    func modelsRequest(_ profile: ConnectionProfile, apiKey: String) -> RequestPlan
    func parseModels(_ json: JSONValue?) -> [String]
    func probeRequest(_ profile: ConnectionProfile, apiKey: String, _ caps: ProviderCapabilities) -> RequestPlan
    func parseProbe(_ json: JSONValue?, fallbackModel: String) -> String
    func chatRequest(_ profile: ConnectionProfile, apiKey: String, _ request: ChatRequest, _ caps: ProviderCapabilities) -> RequestPlan
    func parseFrame(_ data: String) -> StreamFrame
    /// Called when an endpoint rejects a request with 400/422: a reduced capability set worth retrying, or nil.
    func degrade(_ current: ProviderCapabilities, status: Int, body: String) -> ProviderCapabilities?
}

extension ProviderAdapter {
    public var requiresCompletion: Bool { false }
}

public func providerAdapter(_ kind: ProviderKind) -> any ProviderAdapter {
    switch kind {
    case .openai, .mistral, .local: OpenAIAdapter(kind: kind)
    case .anthropic: AnthropicAdapter()
    case .google: GoogleAdapter()
    case .ollama: OllamaAdapter()
    }
}

// MARK: Shared helpers (types.ts)

private let jsonHeaders = ["Accept": "application/json", "Content-Type": "application/json"]

func joinPath(_ baseUrl: String, _ prefix: String, _ path: String) -> String {
    var base = baseUrl
    while base.hasSuffix("/") { base.removeLast() }
    return base.hasSuffix(prefix) ? base + path : base + prefix + path
}

private func rec(_ v: JSONValue?) -> OrderedMap<JSONValue>? { v?.objectValue }
private func readString(_ r: OrderedMap<JSONValue>?, _ key: String) -> String { r?[key]?.stringValue ?? "" }
private func mentions(_ body: String, _ field: String) -> Bool { body.lowercased().contains(field) }

/// `sortedUnique`: de-duplicated, empty ids dropped, sorted with `localeCompare`.
private func sortedUnique(_ models: [String]) -> [String] {
    var seen = Set<String>()
    let unique = models.filter { !$0.isEmpty && seen.insert($0).inserted }
    return unique.sorted { $0.compare($1, options: [], range: nil, locale: Locale(identifier: "en")) == .orderedAscending }
}

/// `JSON.parse` of a frame; nil when it is not JSON (the TypeScript catch returns the empty frame).
private func parseJSON(_ text: String) -> JSONValue? { try? JSONValue.parse(text) }

private func o(_ pairs: [(String, JSONValue)]) -> JSONValue { .object(aiMap(pairs)) }
private func s(_ v: String) -> JSONValue { .string(v) }
private func n(_ v: Int) -> JSONValue { .number(Double(v)) }

private let probePrompt = "Réponds uniquement : OK"

private func temperature(_ request: ChatRequest) -> Double { request.temperature ?? modeTemperature(request.mode) }

/// `JSON.stringify` (compact, insertion order, no sorting).
public func compactJSON(_ v: JSONValue) -> String {
    switch v {
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .number(let d):
        if !d.isFinite { return "null" }
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return "\(d)"
    case .string(let t): return quoteJSON(t)
    case .array(let a): return "[" + a.map(compactJSON).joined(separator: ",") + "]"
    case .object(let m): return "{" + m.entries.map { quoteJSON($0.key) + ":" + compactJSON($0.value) }.joined(separator: ",") + "}"
    }
}

private func quoteJSON(_ t: String) -> String {
    var out = "\""
    for u in t.unicodeScalars {
        switch u {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        case "\u{08}": out += "\\b"
        case "\u{0C}": out += "\\f"
        default:
            if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
        }
    }
    return out + "\""
}

private func messagesJSON(_ messages: [ChatMessage]) -> [JSONValue] {
    messages.map { o([("role", s($0.role.rawValue)), ("content", s($0.content))]) }
}

// MARK: OpenAI chat-completions (also Mistral and every self-hosted /v1 server)

struct OpenAIAdapter: ProviderAdapter {
    let kind: ProviderKind
    var apiKeyRequired: Bool { kind != .local }
    var framing: Framing { .sse }

    private func headers(_ apiKey: String) -> [String: String] {
        var h = jsonHeaders
        if !apiKey.isEmpty { h["Authorization"] = "Bearer \(apiKey)" }
        return h
    }

    private func endpoint(_ base: String, _ path: String) -> String { joinPath(base, "/v1", path) }

    /// `reasoning_effort` speaks in levels; at `auto` the field is left out. The graded branch is gated on
    /// `gradedReasoning` alone (an unrelated refusal must not discard the author's depth).
    private func reasoningFields(_ profile: ConnectionProfile, _ caps: ProviderCapabilities) -> [(String, JSONValue)] {
        if caps.disableReasoning {
            return [("reasoning_effort", s("none")), ("chat_template_kwargs", o([("enable_thinking", .bool(false))]))]
        }
        if caps.gradedReasoning { return [("reasoning_effort", s(profile.reasoningEffort.rawValue))] }
        return []
    }

    func modelsRequest(_ profile: ConnectionProfile, apiKey: String) -> RequestPlan {
        RequestPlan(method: .get, url: endpoint(profile.baseUrl, "/models"), headers: headers(apiKey))
    }

    func parseModels(_ json: JSONValue?) -> [String] {
        guard let data = rec(json)?["data"]?.arrayValue else { return [] }
        return sortedUnique(data.map { readString(rec($0), "id") })
    }

    func probeRequest(_ profile: ConnectionProfile, apiKey: String, _ caps: ProviderCapabilities) -> RequestPlan {
        var body: [(String, JSONValue)] = [
            ("model", s(profile.model)), ("messages", .array([o([("role", s("user")), ("content", s(probePrompt))])])),
        ]
        if caps.temperature { body.append(("temperature", n(0))) }
        body.append(("max_tokens", n(4)))
        body.append(("stream", .bool(false)))
        body += reasoningFields(profile, caps)
        return RequestPlan(method: .post, url: endpoint(profile.baseUrl, "/chat/completions"), headers: headers(apiKey), body: compactJSON(o(body)))
    }

    func parseProbe(_ json: JSONValue?, fallbackModel: String) -> String {
        let m = readString(rec(json), "model")
        return m.isEmpty ? fallbackModel : m
    }

    func chatRequest(_ profile: ConnectionProfile, apiKey: String, _ request: ChatRequest, _ caps: ProviderCapabilities) -> RequestPlan {
        // `/no_think` is inert text for servers that ignore it, so it stays after the structured hints were degraded away.
        let reasoningOff = request.reasoning == .disabled || !profile.reasoningEnabled
        let system = reasoningOff ? request.systemPrompt + "\n/no_think" : request.systemPrompt
        var body: [(String, JSONValue)] = [
            ("model", s(profile.model)),
            ("messages", .array([o([("role", s("system")), ("content", s(system))])] + messagesJSON(request.messages))),
            ("max_tokens", n(profile.maxTokens)), ("stream", .bool(true)),
        ]
        if caps.temperature { body.append(("temperature", .number(temperature(request)))) }
        body += reasoningFields(profile, caps)
        return RequestPlan(method: .post, url: endpoint(profile.baseUrl, "/chat/completions"), headers: headers(apiKey), body: compactJSON(o(body)))
    }

    func parseFrame(_ data: String) -> StreamFrame {
        guard let json = rec(parseJSON(data)) else { return .empty }
        if let error = rec(json["error"]) {
            let m = readString(error, "message")
            return StreamFrame(error: m.isEmpty ? "The endpoint reported an error." : m)
        }
        let choice = json["choices"]?.arrayValue.flatMap { $0.first }.flatMap(rec)
        let payload = rec(choice?["delta"]) ?? rec(choice?["message"])
        let content = payload?["content"]?.stringValue ?? ""
        let reasoning = payload?["reasoning"]?.stringValue ?? ""
        let details = payload?["reasoning_details"]?.arrayValue ?? []
        return StreamFrame(content: content, reasoning: !reasoning.isEmpty || !details.isEmpty)
    }

    func degrade(_ c: ProviderCapabilities, status: Int, body: String) -> ProviderCapabilities? {
        var next = c
        if c.temperature && mentions(body, "temperature") { next.temperature = false; return next }
        if c.gradedReasoning { next.gradedReasoning = false; return next }
        if c.reasoning || c.disableReasoning { next.reasoning = false; next.disableReasoning = false; return next }
        if c.temperature { next.temperature = false; return next }
        return nil
    }
}

// MARK: Anthropic Messages

struct AnthropicAdapter: ProviderAdapter {
    var kind: ProviderKind { .anthropic }
    var apiKeyRequired: Bool { true }
    var framing: Framing { .sse }

    private func headers(_ apiKey: String) -> [String: String] {
        var h = jsonHeaders
        h["anthropic-version"] = "2023-06-01"
        if !apiKey.isEmpty { h["x-api-key"] = apiKey }
        return h
    }

    private func endpoint(_ base: String, _ path: String) -> String { joinPath(base, "/v1", path) }

    /// A user-led, strictly alternating conversation: leading assistant turns are dropped, equal neighbours merged.
    private func alternating(_ messages: [ChatMessage]) -> [ChatMessage] {
        var result: [ChatMessage] = []
        for m in messages {
            if result.isEmpty && m.role != .user { continue }
            if let last = result.last, last.role == m.role {
                result[result.count - 1].content = last.content + "\n\n" + m.content
                continue
            }
            result.append(m)
        }
        return result
    }

    /// Depth travels in `output_config.effort`; `thinking` only carries on/off. At `auto` the effort is omitted.
    private func thinking(_ profile: ConnectionProfile, _ caps: ProviderCapabilities) -> [(String, JSONValue)] {
        if caps.reasoning {
            var out: [(String, JSONValue)] = [("thinking", o([("type", s("adaptive"))]))]
            if caps.gradedReasoning { out.append(("output_config", o([("effort", s(profile.reasoningEffort.rawValue))]))) }
            return out
        }
        if caps.disableReasoning { return [("thinking", o([("type", s("disabled"))]))] }
        return []
    }

    func modelsRequest(_ profile: ConnectionProfile, apiKey: String) -> RequestPlan {
        RequestPlan(method: .get, url: endpoint(profile.baseUrl, "/models") + "?limit=1000", headers: headers(apiKey))
    }

    func parseModels(_ json: JSONValue?) -> [String] {
        guard let data = rec(json)?["data"]?.arrayValue else { return [] }
        return sortedUnique(data.map { readString(rec($0), "id") })
    }

    func probeRequest(_ profile: ConnectionProfile, apiKey: String, _ caps: ProviderCapabilities) -> RequestPlan {
        // Reasoning is left out: a 16-token budget would be spent thinking.
        var body: [(String, JSONValue)] = [
            ("model", s(profile.model)), ("max_tokens", n(16)),
            ("messages", .array([o([("role", s("user")), ("content", s(probePrompt))])])), ("stream", .bool(false)),
        ]
        if caps.temperature { body.append(("temperature", n(0))) }
        return RequestPlan(method: .post, url: endpoint(profile.baseUrl, "/messages"), headers: headers(apiKey), body: compactJSON(o(body)))
    }

    func parseProbe(_ json: JSONValue?, fallbackModel: String) -> String {
        let m = readString(rec(json), "model")
        return m.isEmpty ? fallbackModel : m
    }

    func chatRequest(_ profile: ConnectionProfile, apiKey: String, _ request: ChatRequest, _ caps: ProviderCapabilities) -> RequestPlan {
        var body: [(String, JSONValue)] = [
            ("model", s(profile.model)), ("max_tokens", n(profile.maxTokens)), ("system", s(request.systemPrompt)),
            ("messages", .array(messagesJSON(alternating(request.messages)))), ("stream", .bool(true)),
        ]
        body += thinking(profile, caps)
        if caps.temperature { body.append(("temperature", .number(temperature(request)))) }
        return RequestPlan(method: .post, url: endpoint(profile.baseUrl, "/messages"), headers: headers(apiKey), body: compactJSON(o(body)))
    }

    func parseFrame(_ data: String) -> StreamFrame {
        guard let json = rec(parseJSON(data)) else { return .empty }
        let type = readString(json, "type")
        if type == "error" {
            let m = readString(rec(json["error"]), "message")
            return StreamFrame(error: m.isEmpty ? "The endpoint reported an error." : m)
        }
        if type == "content_block_start" {
            return StreamFrame(reasoning: readString(rec(json["content_block"]), "type") == "thinking")
        }
        if type == "content_block_delta" {
            let delta = rec(json["delta"])
            switch readString(delta, "type") {
            case "text_delta": return StreamFrame(content: readString(delta, "text"))
            case "thinking_delta": return StreamFrame(reasoning: true)
            default: return .empty
            }
        }
        // A non-streaming body (the probe, or a server that ignored `stream`) carries content blocks directly.
        if let blocks = json["content"]?.arrayValue {
            let text = blocks.map { readString(rec($0), "type") == "text" ? readString(rec($0), "text") : "" }.joined()
            return StreamFrame(content: text, reasoning: blocks.contains { readString(rec($0), "type") == "thinking" })
        }
        return .empty
    }

    func degrade(_ c: ProviderCapabilities, status: Int, body: String) -> ProviderCapabilities? {
        var dropped = c
        dropped.reasoning = false; dropped.gradedReasoning = false; dropped.disableReasoning = false
        var next = c
        if c.temperature && mentions(body, "temperature") { next.temperature = false; return next }
        // `output_config` is refused by models predating the effort parameter, while `thinking` itself is accepted.
        if c.gradedReasoning && mentions(body, "effort") { next.gradedReasoning = false; return next }
        if (c.reasoning || c.disableReasoning) && mentions(body, "thinking") { return dropped }
        if c.temperature { next.temperature = false; return next }
        if c.gradedReasoning { next.gradedReasoning = false; return next }
        if c.reasoning || c.disableReasoning { return dropped }
        return nil
    }
}

// MARK: Google Gemini

struct GoogleAdapter: ProviderAdapter {
    var kind: ProviderKind { .google }
    var apiKeyRequired: Bool { true }
    var framing: Framing { .sse }

    private func headers(_ apiKey: String) -> [String: String] {
        var h = jsonHeaders
        if !apiKey.isEmpty { h["x-goog-api-key"] = apiKey }
        return h
    }

    private func modelId(_ model: String) -> String { model.hasPrefix("models/") ? String(model.dropFirst(7)) : model }
    private func endpoint(_ base: String, _ path: String) -> String { joinPath(base, "/v1beta", path) }

    private static let budgets: [ReasoningEffort: Int] = [.low: 2_048, .medium: 8_192, .high: 24_576]

    private func generationConfig(_ profile: ConnectionProfile, _ caps: ProviderCapabilities, _ temperature: Double) -> JSONValue {
        var c: [(String, JSONValue)] = [("maxOutputTokens", n(profile.maxTokens))]
        if caps.temperature { c.append(("temperature", .number(temperature))) }
        if caps.reasoning {
            let budget = caps.gradedReasoning && profile.reasoningEffort != .auto ? Self.budgets[profile.reasoningEffort] ?? -1 : -1
            c.append(("thinkingConfig", o([("thinkingBudget", n(budget))])))
        } else if caps.disableReasoning {
            c.append(("thinkingConfig", o([("thinkingBudget", n(0))])))
        }
        return o(c)
    }

    func modelsRequest(_ profile: ConnectionProfile, apiKey: String) -> RequestPlan {
        RequestPlan(method: .get, url: endpoint(profile.baseUrl, "/models") + "?pageSize=1000", headers: headers(apiKey))
    }

    func parseModels(_ json: JSONValue?) -> [String] {
        guard let models = rec(json)?["models"]?.arrayValue else { return [] }
        return sortedUnique(
            models.flatMap { item -> [String] in
                let r = rec(item)
                if let methods = r?["supportedGenerationMethods"]?.arrayValue, !methods.contains(.string("generateContent")) { return [] }
                return [modelId(readString(r, "name"))]
            })
    }

    func probeRequest(_ profile: ConnectionProfile, apiKey: String, _ caps: ProviderCapabilities) -> RequestPlan {
        var cfg: [(String, JSONValue)] = [("maxOutputTokens", n(16))]
        if caps.temperature { cfg.append(("temperature", n(0))) }
        if caps.disableReasoning { cfg.append(("thinkingConfig", o([("thinkingBudget", n(0))]))) }
        let body = o([
            ("contents", .array([o([("role", s("user")), ("parts", .array([o([("text", s(probePrompt))])]))])])),
            ("generationConfig", o(cfg)),
        ])
        return RequestPlan(
            method: .post, url: endpoint(profile.baseUrl, "/models/\(modelId(profile.model)):generateContent"), headers: headers(apiKey),
            body: compactJSON(body))
    }

    func parseProbe(_ json: JSONValue?, fallbackModel: String) -> String {
        let m = readString(rec(json), "modelVersion")
        return m.isEmpty ? fallbackModel : m
    }

    func chatRequest(_ profile: ConnectionProfile, apiKey: String, _ request: ChatRequest, _ caps: ProviderCapabilities) -> RequestPlan {
        let body = o([
            ("systemInstruction", o([("parts", .array([o([("text", s(request.systemPrompt))])]))])),
            (
                "contents",
                .array(
                    request.messages.map {
                        o([("role", s($0.role == .assistant ? "model" : "user")), ("parts", .array([o([("text", s($0.content))])]))])
                    })
            ),
            ("generationConfig", generationConfig(profile, caps, temperature(request))),
        ])
        return RequestPlan(
            method: .post, url: endpoint(profile.baseUrl, "/models/\(modelId(profile.model)):streamGenerateContent") + "?alt=sse",
            headers: headers(apiKey), body: compactJSON(body))
    }

    func parseFrame(_ data: String) -> StreamFrame {
        guard let json = rec(parseJSON(data)) else { return .empty }
        if let error = rec(json["error"]) {
            let m = readString(error, "message")
            return StreamFrame(error: m.isEmpty ? "The endpoint reported an error." : m)
        }
        let first = json["candidates"]?.arrayValue.flatMap { $0.first }
        guard let parts = rec(rec(first)?["content"])?["parts"]?.arrayValue else { return .empty }
        var content = "", reasoning = false
        for part in parts {
            let r = rec(part)
            if r?["thought"] == .bool(true) { reasoning = true; continue }
            content += readString(r, "text")
        }
        return StreamFrame(content: content, reasoning: reasoning)
    }

    func degrade(_ c: ProviderCapabilities, status: Int, body: String) -> ProviderCapabilities? {
        var dropped = c
        dropped.reasoning = false; dropped.gradedReasoning = false; dropped.disableReasoning = false
        var next = c
        if c.gradedReasoning && mentions(body, "thinking") { next.gradedReasoning = false; return next }
        if (c.reasoning || c.disableReasoning) && mentions(body, "thinking") { return dropped }
        if c.temperature && mentions(body, "temperature") { next.temperature = false; return next }
        if c.gradedReasoning { next.gradedReasoning = false; return next }
        if c.reasoning || c.disableReasoning { return dropped }
        if c.temperature { next.temperature = false; return next }
        return nil
    }
}

// MARK: Ollama native (newline-delimited JSON)

struct OllamaAdapter: ProviderAdapter {
    var kind: ProviderKind { .ollama }
    var apiKeyRequired: Bool { false }
    var framing: Framing { .ndjson }

    private func headers(_ apiKey: String) -> [String: String] {
        var h = jsonHeaders
        if !apiKey.isEmpty { h["Authorization"] = "Bearer \(apiKey)" }
        return h
    }

    private func endpoint(_ base: String, _ path: String) -> String { joinPath(base, "/api", path) }

    private func think(_ profile: ConnectionProfile, _ caps: ProviderCapabilities) -> [(String, JSONValue)] {
        if caps.reasoning {
            return [("think", caps.gradedReasoning && profile.reasoningEffort != .auto ? s(profile.reasoningEffort.rawValue) : .bool(true))]
        }
        if caps.disableReasoning { return [("think", .bool(false))] }
        return []
    }

    private func options(_ maxTokens: Int, _ caps: ProviderCapabilities, _ temperature: Double) -> JSONValue {
        var out: [(String, JSONValue)] = [("num_predict", n(maxTokens))]
        if caps.temperature { out.append(("temperature", .number(temperature))) }
        return o(out)
    }

    func modelsRequest(_ profile: ConnectionProfile, apiKey: String) -> RequestPlan {
        RequestPlan(method: .get, url: endpoint(profile.baseUrl, "/tags"), headers: headers(apiKey))
    }

    func parseModels(_ json: JSONValue?) -> [String] {
        guard let models = rec(json)?["models"]?.arrayValue else { return [] }
        return sortedUnique(
            models.map { item in
                let r = rec(item)
                let model = readString(r, "model")
                return model.isEmpty ? readString(r, "name") : model
            })
    }

    func probeRequest(_ profile: ConnectionProfile, apiKey: String, _ caps: ProviderCapabilities) -> RequestPlan {
        let body = o([
            ("model", s(profile.model)), ("messages", .array([o([("role", s("user")), ("content", s(probePrompt))])])),
            ("stream", .bool(false)), ("options", options(16, caps, 0)),
        ])
        return RequestPlan(method: .post, url: endpoint(profile.baseUrl, "/chat"), headers: headers(apiKey), body: compactJSON(body))
    }

    func parseProbe(_ json: JSONValue?, fallbackModel: String) -> String {
        let m = readString(rec(json), "model")
        return m.isEmpty ? fallbackModel : m
    }

    func chatRequest(_ profile: ConnectionProfile, apiKey: String, _ request: ChatRequest, _ caps: ProviderCapabilities) -> RequestPlan {
        var body: [(String, JSONValue)] = [
            ("model", s(profile.model)),
            ("messages", .array([o([("role", s("system")), ("content", s(request.systemPrompt))])] + messagesJSON(request.messages))),
            ("stream", .bool(true)), ("options", options(profile.maxTokens, caps, temperature(request))),
        ]
        body += think(profile, caps)
        return RequestPlan(method: .post, url: endpoint(profile.baseUrl, "/chat"), headers: headers(apiKey), body: compactJSON(o(body)))
    }

    func parseFrame(_ data: String) -> StreamFrame {
        guard let json = rec(parseJSON(data)) else { return .empty }
        let error = readString(json, "error")
        if !error.isEmpty { return StreamFrame(error: error) }
        let message = rec(json["message"])
        return StreamFrame(content: readString(message, "content"), reasoning: !readString(message, "thinking").isEmpty)
    }

    func degrade(_ c: ProviderCapabilities, status: Int, body: String) -> ProviderCapabilities? {
        var dropped = c
        dropped.reasoning = false; dropped.gradedReasoning = false; dropped.disableReasoning = false
        var next = c
        if c.gradedReasoning && mentions(body, "think") { next.gradedReasoning = false; return next }
        if (c.reasoning || c.disableReasoning) && mentions(body, "think") { return dropped }
        if c.gradedReasoning { next.gradedReasoning = false; return next }
        if c.reasoning || c.disableReasoning { return dropped }
        if c.temperature { next.temperature = false; return next }
        return nil
    }
}
