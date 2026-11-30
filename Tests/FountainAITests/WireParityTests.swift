import FountainCore
import Foundation
import Testing

@testable import FountainAI

// Parity of the Swift adapters with the TypeScript ones. The goldens (`Fixtures/ai-wire/*.json`) are written by
// `native/scripts/oracle-ai-wire.ts` (at the tag `electron-final`), which RUNS the TypeScript adapters, stream reader and sanitizer on
// synthetic inputs (no request is sent, no key is read).

enum Wire {
    static func load(_ name: String) throws -> JSONValue {
        let url = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/ai-wire/\(name).json")
        return try JSONValue.parse(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    static func profile(_ v: JSONValue) -> ConnectionProfile {
        let o = v.objectValue!
        return ConnectionProfile(
            id: o["id"]!.stringValue!, name: o["name"]!.stringValue!, provider: ProviderKind(rawValue: o["provider"]!.stringValue!)!,
            baseUrl: o["baseUrl"]!.stringValue!, model: o["model"]!.stringValue!, timeoutMs: Int(o["timeoutMs"]!.numberValue!),
            maxTokens: Int(o["maxTokens"]!.numberValue!), reasoningEnabled: o["reasoningEnabled"]!.boolValue!,
            reasoningEffort: ReasoningEffort(rawValue: o["reasoningEffort"]!.stringValue!)!)
    }

    static func caps(_ v: JSONValue) -> ProviderCapabilities {
        let o = v.objectValue!
        return ProviderCapabilities(
            reasoning: o["reasoning"]!.boolValue!, gradedReasoning: o["gradedReasoning"]!.boolValue!,
            disableReasoning: o["disableReasoning"]!.boolValue!, temperature: o["temperature"]!.boolValue!)
    }

    static func request(_ v: JSONValue) -> ChatRequest {
        let o = v.objectValue!
        return ChatRequest(
            requestId: o["requestId"]!.stringValue!, mode: o["mode"]!.stringValue! == "factual" ? .factual : .creative,
            systemPrompt: o["systemPrompt"]!.stringValue!,
            messages: o["messages"]!.arrayValue!.map {
                ChatMessage($0.objectValue!["role"]!.stringValue! == "user" ? .user : .assistant, $0.objectValue!["content"]!.stringValue!)
            },
            temperature: o["temperature"]?.numberValue, reasoning: o["reasoning"]?.stringValue == "disabled" ? .disabled : .profile)
    }

    static func frame(_ f: StreamFrame) -> JSONValue {
        var m = OrderedMap<JSONValue>()
        m["content"] = .string(f.content)
        m["reasoning"] = .bool(f.reasoning)
        if let e = f.error { m["error"] = .string(e) }
        return .object(m)
    }
}

@Suite struct WireParityTests {
    private static func check(_ plan: RequestPlan, _ expected: JSONValue, _ label: String) -> String? {
        let e = expected.objectValue!
        if plan.method.rawValue != e["method"]!.stringValue! { return "\(label): method \(plan.method)" }
        if plan.url != e["url"]!.stringValue! { return "\(label): url \(plan.url) != \(e["url"]!.stringValue!)" }
        var headers: [String: JSONValue] = [:]
        for (k, v) in e["headers"]!.objectValue!.entries { headers[k] = v }
        if Set(plan.headers.keys) != Set(headers.keys) { return "\(label): header names \(plan.headers.keys.sorted()) != \(headers.keys.sorted())" }
        for (k, v) in plan.headers where headers[k] != .string(v) { return "\(label): header \(k)" }
        if let text = e["bodyText"]!.stringValue {
            // The exact text: key order and number formatting are part of the wire format.
            if plan.body != text { return "\(label): body\n  swift: \(plan.body ?? "nil")\n  ts:    \(text)" }
        } else if plan.body != nil { return "\(label): unexpected body" }
        return nil
    }

    @Test func requestPlansMatchTypeScript() throws {
        let plans = try Wire.load("plans").arrayValue!
        #expect(plans.count > 2_000)
        var failures: [String] = []
        for (index, item) in plans.enumerated() {
            let o = item.objectValue!
            let kind = o["kind"]!.stringValue!
            let provider = ProviderKind(rawValue: o["provider"]!.stringValue!)!
            let profile = Wire.profile(o["profile"]!)
            let adapter = providerAdapter(provider)
            let plan: RequestPlan
            switch kind {
            case "probe": plan = adapter.probeRequest(profile, apiKey: "TEST-KEY-NOT-REAL", Wire.caps(o["caps"]!))
            case "models": plan = adapter.modelsRequest(profile, apiKey: "TEST-KEY-NOT-REAL")
            case "models-nokey": plan = adapter.modelsRequest(profile, apiKey: "")
            default:
                let key = o["plan"]!.objectValue!["headers"]!.objectValue!.entries.contains { ["authorization", "x-api-key", "x-goog-api-key"].contains($0.key.lowercased()) }
                plan = adapter.chatRequest(profile, apiKey: key ? "TEST-KEY-NOT-REAL" : "", Wire.request(o["request"]!), Wire.caps(o["caps"]!))
            }
            if let failure = Self.check(plan, o["plan"]!, "#\(index) \(kind) \(provider.rawValue)") { failures.append(failure); if failures.count > 5 { break } }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func modelListsProbesAndFramesMatchTypeScript() throws {
        for item in try Wire.load("adapters").arrayValue! {
            let o = item.objectValue!
            let provider = ProviderKind(rawValue: o["provider"]!.stringValue!)!
            let adapter = providerAdapter(provider)
            #expect(adapter.apiKeyRequired == o["apiKeyRequired"]!.boolValue!, "\(provider) apiKeyRequired")
            #expect((adapter.framing == .sse) == (o["framing"]!.stringValue! == "sse"), "\(provider) framing")
            for m in o["models"]!.arrayValue! {
                let expected = m.objectValue!["parsed"]!.arrayValue!.map { $0.stringValue! }
                #expect(adapter.parseModels(m.objectValue!["json"]) == expected, "\(provider) models \(compactJSON(m.objectValue!["json"]!))")
            }
            for p in o["probes"]!.arrayValue! {
                #expect(adapter.parseProbe(p.objectValue!["json"], fallbackModel: "fallback-model") == p.objectValue!["parsed"]!.stringValue!, "\(provider) probe")
            }
            for f in o["frames"]!.arrayValue! {
                let data = f.objectValue!["data"]!.stringValue!
                let expected = f.objectValue!["parsed"]!.objectValue!
                let frame = adapter.parseFrame(data)
                #expect(frame.content == (expected["content"]?.stringValue ?? ""), "\(provider) frame \(data)")
                #expect(frame.reasoning == (expected["reasoning"]?.boolValue ?? false), "\(provider) frame reasoning \(data)")
                #expect(frame.error == expected["error"]?.stringValue, "\(provider) frame error \(data)")
            }
        }
    }

    @Test func degradationLaddersMatchTypeScript() throws {
        let cases = try Wire.load("degrade").arrayValue!
        #expect(cases.count == 800)
        var bad = 0
        for item in cases {
            let o = item.objectValue!
            let adapter = providerAdapter(ProviderKind(rawValue: o["provider"]!.stringValue!)!)
            let next = adapter.degrade(Wire.caps(o["caps"]!), status: 400, body: o["body"]!.stringValue!)
            let expected = o["next"]!.isNull ? nil : Wire.caps(o["next"]!)
            if next != expected { bad += 1 }
        }
        #expect(bad == 0)
    }

    @Test func configSanitizerAndOriginsMatchTypeScript() throws {
        for item in try Wire.load("config").arrayValue! {
            let o = item.objectValue!
            let swift = AiConfig.sanitize(o["raw"])
            #expect(compactJSON(swift.toJSON()) == compactJSON(o["sanitized"]!).replacingOccurrences(of: "\"version\":1,", with: "\"version\":1,"), "config \(compactJSON(o["raw"]!))")
        }
        for item in try Wire.load("origins").arrayValue! {
            let o = item.objectValue!
            #expect(aiEndpointOrigin(o["url"]!.stringValue!) == o["origin"]?.stringValue, "origin \(o["url"]!.stringValue!)")
        }
    }
}
