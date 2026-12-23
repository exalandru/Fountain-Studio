import FountainCore
import Foundation

// Requests on the ChatGPT plan: `POST /v1/responses` in the documented shape (preview limitations): `input` as an
// array, `instructions` for the system text (no system message), `store: false`, `stream: true`, and none of the
// unsupported fields (no temperature, no output limit). Success is `response.completed` and nothing else.

struct ChatGPTPlanAdapter: ProviderAdapter {
    var kind: ProviderKind { .openai }
    var apiKeyRequired: Bool { true }
    var framing: Framing { .sse }
    var requiresCompletion: Bool { true }

    private func headers(_ token: String) -> [String: String] {
        ["Accept": "text/event-stream", "Content-Type": "application/json", "Authorization": "Bearer " + token]
    }

    // The profile's address is never used: an access token goes to the documented origin only.
    func modelsRequest(_ profile: ConnectionProfile, apiKey: String) -> RequestPlan {
        RequestPlan(method: .get, url: ChatGPT.modelsURL, headers: headers(apiKey))
    }

    func parseModels(_ json: JSONValue?) -> [String] { [] }

    private func body(_ model: String, system: String?, messages: [ChatMessage], effort: String?) -> String {
        var body: [(String, JSONValue)] = [("model", .string(model))]
        if let system { body.append(("instructions", .string(system))) }
        body.append((
            "input",
            .array(messages.map { .object(aiMap([("role", .string($0.role.rawValue)), ("content", .string($0.content))])) })))
        if let effort { body.append(("reasoning", .object(aiMap([("effort", .string(effort))])))) }
        body.append(("store", .bool(false)))
        body.append(("stream", .bool(true)))
        return compactJSON(.object(aiMap(body)))
    }

    private func effort(_ profile: ConnectionProfile, _ caps: ProviderCapabilities) -> String? {
        if caps.disableReasoning { return "none" }
        return caps.gradedReasoning ? profile.reasoningEffort.rawValue : nil
    }

    func probeRequest(_ profile: ConnectionProfile, apiKey: String, _ caps: ProviderCapabilities) -> RequestPlan {
        chatRequest(
            profile, apiKey: apiKey,
            ChatRequest(mode: .factual, systemPrompt: "", messages: [ChatMessage(.user, "Reply only: OK")]), caps)
    }

    func parseProbe(_ json: JSONValue?, fallbackModel: String) -> String { fallbackModel }

    func chatRequest(_ profile: ConnectionProfile, apiKey: String, _ request: ChatRequest, _ caps: ProviderCapabilities) -> RequestPlan {
        RequestPlan(
            method: .post, url: ChatGPT.responsesURL, headers: headers(apiKey),
            body: body(
                profile.model, system: request.systemPrompt.isEmpty ? nil : request.systemPrompt, messages: request.messages,
                effort: effort(profile, caps)))
    }

    func parseFrame(_ data: String) -> StreamFrame {
        guard let json = (try? JSONValue.parse(data))?.objectValue else { return StreamFrame() }
        let type = json["type"]?.stringValue ?? ""
        switch type {
        case "response.output_text.delta": return StreamFrame(content: json["delta"]?.stringValue ?? "")
        case "response.completed": return StreamFrame(completed: true)
        case "response.failed", "error":
            let error = json["response"]?.objectValue?["error"]?.objectValue ?? json["error"]?.objectValue ?? json
            let code = error["code"]?.stringValue ?? ""
            return StreamFrame(error: error["message"]?.stringValue ?? type, errorCode: code.isEmpty ? type : code)
        case "response.incomplete": return StreamFrame(error: type, errorCode: type)
        default:
            let item = json["item"]?.objectValue?["type"]?.stringValue
            return StreamFrame(reasoning: type.hasPrefix("response.reasoning") || item == "reasoning")
        }
    }

    /// The only optional field is `reasoning`; a model that refuses a level (GPT-6.2 refuses `none`) gets none.
    func degrade(_ current: ProviderCapabilities, status: Int, body: String) -> ProviderCapabilities? {
        guard current.reasoning || current.gradedReasoning || current.disableReasoning, body.lowercased().contains("reasoning") else { return nil }
        var next = current
        next.reasoning = false
        next.gradedReasoning = false
        next.disableReasoning = false
        return next
    }
}

/// The API refused the access token (renew it once, then give up).
struct PlanTokenRefused: Error {}

/// The documented error codes and admission statuses of a plan request. `detail` keeps the status, the code and the
/// request ID, never a token.
func planError(status: Int?, code: String?, param: String?, detail: String, requestID: String?) -> Error {
    var facts: [String] = []
    if let status { facts.append("HTTP \(status)") }
    if let code { facts.append(code) }
    if let requestID { facts.append(requestID) }
    let trace = facts.joined(separator: " · ")
    switch code {
    case "subscription_sharing_usage_limit_exceeded": return AiError(.usageLimit, trace)
    case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return AiError(.planUnavailable, trace)
    case "subscription_sharing_user_not_eligible": return AiError(.planNotEligible, trace)
    case "subscription_sharing_unsupported_capability": return AiError(.invalidRequest, [param, trace].compactMap { $0 }.joined(separator: " · "))
    case "subscription_sharing_route_not_supported", "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
        return AiError(.planRefused, trace)
    case "context_length_exceeded": return AiError(.contextLength, trace)
    case "response.incomplete": return AiError(.truncated, trace)
    default: break
    }
    switch status {
    case 401: return PlanTokenRefused()
    case 403: return AiError(.planRefused, [detail, trace].filter { !$0.isEmpty }.joined(separator: " · "))
    case 429: return AiError(.rateLimit, trace)
    case 503: return AiError(.planUnavailable, trace)
    case 400, 422: return AiError(.invalidRequest, [detail, trace].filter { !$0.isEmpty }.joined(separator: " · "))
    default: return AiError(.unknown, [detail, trace].filter { !$0.isEmpty }.joined(separator: " · "))
    }
}

/// Reads a refusal body: the standard `error` object, or the admission's `{"detail": …}`.
func planError(status: Int, body: String, headers: [String: String]) -> Error {
    let root = (try? JSONValue.parse(body))?.objectValue
    let error = root?["error"]?.objectValue
    let detail = error?["message"]?.stringValue ?? root?["detail"]?.stringValue ?? ""
    return planError(
        status: status, code: error?["code"]?.stringValue, param: error?["param"]?.stringValue, detail: String(detail.prefix(200)),
        requestID: headers["x-request-id"])
}
