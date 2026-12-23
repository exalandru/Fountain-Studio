import FountainCore
import Foundation
import Testing

@testable import FountainAI

// The stream reader against the TypeScript one (recorded-shaped wire samples), and the client's behaviour
// over the stub transport: degradation, errors, cancellation, deadlines, limits.

@Suite struct StreamParityTests {
    private static func response(_ text: String, contentType: String, pieces: Int) -> TransportResponse {
        let reply = StubTransport.Reply(headers: ["content-type": contentType], chunks: StubTransport.Reply.split(Data(text.utf8), pieces))
        let (stream, c) = AsyncThrowingStream<Data, Error>.makeStream()
        for chunk in reply.chunks { c.yield(chunk) }
        c.finish()
        return TransportResponse(status: 200, headers: reply.headers, body: stream)
    }

    private final class Sink: @unchecked Sendable {
        var chunks: [String] = []
        var reasoning = 0
    }

    @Test func recordedWireSamplesReadLikeTheTypeScriptReader() async throws {
        let samples = try Wire.load("streams").arrayValue!
        #expect(samples.count >= 25)
        for item in samples {
            let o = item.objectValue!
            let name = o["name"]!.stringValue!
            let adapter = providerAdapter(ProviderKind(rawValue: o["provider"]!.stringValue!)!)
            let expected = o["expected"]!.objectValue!
            let text = o["text"]!.stringValue!
            let byteCount = text.utf8.count
            // Whole, in 2 / 3 / 7 pieces, and one byte at a time: the split must not matter.
            for pieces in [1, 2, 3, 7, max(1, byteCount)] {
                let limits = RequestLimits(timeoutMs: 60_000)
                let guardian = RequestGuard(limits: limits)
                defer { guardian.dispose() }
                let sink = Sink()
                let outcome = try await readProviderStream(
                    Self.response(text, contentType: o["contentType"]!.stringValue!, pieces: pieces), framing: adapter.framing,
                    parseFrame: { adapter.parseFrame($0) }, onChunk: { sink.chunks.append($0) }, onReasoning: { sink.reasoning += 1 },
                    guardian: guardian, limits: limits)
                let label = "\(name) split in \(pieces)"
                #expect(sink.chunks == expected["chunks"]!.arrayValue!.map { $0.stringValue! }, "\(label): chunks")
                #expect(Double(sink.reasoning) == expected["reasoningSignals"]!.numberValue!, "\(label): reasoning signals")
                #expect(outcome.contentReceived == expected["contentReceived"]!.boolValue!, "\(label): contentReceived")
                #expect(outcome.reasoningReceived == expected["reasoningReceived"]!.boolValue!, "\(label): reasoningReceived")
                #expect(outcome.error == expected["error"]?.stringValue, "\(label): error")
            }
        }
    }
}

// MARK: Client over the stub

private let key = "TEST-KEY-NOT-REAL"

private func openAI(effort: ReasoningEffort = .auto, reasoning: Bool = false) -> ConnectionProfile {
    ConnectionProfile(
        id: "p", name: "P", provider: .openai, baseUrl: "http://stub.invalid", model: "m", timeoutMs: 60_000, maxTokens: 512,
        reasoningEnabled: reasoning, reasoningEffort: effort)
}

private func request(_ content: String = "Bonjour") -> ChatRequest {
    ChatRequest(requestId: "r", mode: .factual, systemPrompt: "S", messages: [ChatMessage(.user, content)])
}

private let okStream = "data: {\"choices\":[{\"delta\":{\"content\":\"Bon\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"jour\"}}]}\n\ndata: [DONE]\n\n"

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AiEvent] = []
    func add(_ e: AiEvent) { lock.lock(); items.append(e); lock.unlock() }
    var all: [AiEvent] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite struct ClientTests {
    @Test func streamsChunksInOrderAndReturnsTheText() async throws {
        let stub = StubTransport { _, _ in .sse(okStream, pieces: 5) }
        let client = AiClient(transport: stub)
        let events = Events()
        let out = try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test", onEvent: { events.add($0) })
        #expect(out.text == "Bonjour")
        #expect(events.all == [.chunk("Bon"), .chunk("jour")])
        #expect(stub.requests.count == 1)
        #expect(stub.requests[0].command == "test")
        #expect(stub.requests[0].plan.url == "http://stub.invalid/v1/chat/completions")
    }

    @Test func aTemperatureRefusalIsDegradedOnceAndRememberedPerModel() async throws {
        let stub = StubTransport { plan, index in
            if plan.body?.contains("\"temperature\"") == true {
                return .json("{\"error\":{\"message\":\"Unsupported parameter: temperature\"}}", status: 400)
            }
            return .sse(okStream)
        }
        let client = AiClient(transport: stub)
        _ = try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        #expect(stub.requests.count == 2)
        #expect(stub.requests[0].plan.body!.contains("\"temperature\""))
        #expect(!stub.requests[1].plan.body!.contains("\"temperature\""))
        // The memo: the next request goes without it at once, and another model is still tried with it.
        _ = try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        #expect(stub.requests.count == 3)
        #expect(!stub.requests[2].plan.body!.contains("\"temperature\""))
        var other = openAI()
        other.model = "other"
        _ = try await client.chat(profile: other, apiKey: key, request: request(), command: "test")
        // The other model's first attempt still asks with a temperature (the stub refuses it, the retry drops it).
        #expect(stub.requests[3].plan.body!.contains("\"temperature\""))
    }

    @Test func theLadderStopsAtFourAttemptsAndReportsTheRefusal() async throws {
        let stub = StubTransport { _, _ in .json("{\"error\":{\"message\":\"nope\"}}", status: 400) }
        let client = AiClient(transport: stub)
        let error = await #expect(throws: AiError.self) {
            _ = try await client.chat(profile: openAI(effort: .high, reasoning: true), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .invalidRequest)
        #expect(stub.requests.count <= AiClient.maxAttempts)
        // The graded level went first, then reasoning, then temperature.
        let bodies = stub.requests.map { $0.plan.body! }
        #expect(bodies[0].contains("\"reasoning_effort\":\"high\""))
        #expect(!bodies.last!.contains("reasoning_effort"))
    }

    @Test(arguments: [
        (401, AiErrorCode.unauthorized), (403, .unauthorized), (429, .rateLimit), (529, .rateLimit), (500, .unknown), (404, .unknown),
    ]) func httpStatusesMapToErrorCodes(_ status: Int, _ code: AiErrorCode) async {
        let stub = StubTransport { _, _ in .json("{\"error\":\"x\"}", status: status) }
        let error = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: stub).chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == code)
    }

    @Test func aContextWindowRefusalIsRecognised() async {
        let stub = StubTransport { _, _ in .json("{\"error\":{\"message\":\"maximum context length exceeded\"}}", status: 413) }
        let error = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: stub).chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .contextLength)
    }

    @Test func aFailedConnectionIsANetworkError() async {
        let stub = StubTransport { _, _ in StubTransport.Reply(headers: ["content-type": "text/event-stream"], chunks: [], failure: .notConnectedToInternet) }
        let error = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: stub).chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .network)
    }

    @Test func anInStreamErrorAndAnEmptyAnswerAreReported() async {
        let inStream = StubTransport { _, _ in .sse("data: {\"error\":{\"message\":\"overloaded\"}}\n\n") }
        let e1 = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: inStream).chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(e1 == AiError(.unknown, "overloaded"))
        let thinking = StubTransport { _, _ in .sse("data: {\"choices\":[{\"delta\":{\"reasoning\":\"hm\"}}]}\n\ndata: [DONE]\n\n") }
        let e2 = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: thinking).chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(e2?.code == .emptyResponse)
        #expect(e2?.detail.contains("reasoning") == true)
        let nothing = StubTransport { _, _ in .sse("") }
        let e3 = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: nothing).chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(e3?.code == .emptyResponse)
    }

    @Test func cancellingTheCallingTaskCancelsTheRequest() async {
        let stub = StubTransport { _, _ in StubTransport.Reply(hangs: true) }
        let client = AiClient(transport: stub)
        let task = Task { try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test") }
        try? await Task.sleep(for: .milliseconds(80))
        task.cancel()
        let result = await task.result
        guard case .failure(let error) = result else { Issue.record("expected a failure"); return }
        #expect((error as? AiError)?.code == .cancelled)
    }

    @Test func cancellingWhileTheAnswerStreamsStopsIt() async {
        let stub = StubTransport { _, _ in .sse(okStream, pieces: 40, delayMs: 30) }
        let client = AiClient(transport: stub)
        let task = Task { try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test") }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        guard case .failure(let error) = await task.result else { Issue.record("expected a failure"); return }
        #expect((error as? AiError)?.code == .cancelled)
    }

    @Test func theDeadlineEndsAnExchangeThatNeverAnswers() async {
        let stub = StubTransport { _, _ in StubTransport.Reply(hangs: true) }
        let client = AiClient(transport: stub, limits: { _ in RequestLimits(timeoutMs: 120, idleMs: 10_000) })
        let started = ContinuousClock.now
        let error = await #expect(throws: AiError.self) {
            _ = try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .timeout)
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func theIdleLimitEndsAStreamThatWentSilent() async {
        // Two frames, then a gap longer than the idle limit.
        let stub = StubTransport { _, _ in
            StubTransport.Reply(headers: ["content-type": "text/event-stream"], chunks: [Data("data: {\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\n\n".utf8)] + [Data(), Data()], delayMs: 400)
        }
        let client = AiClient(transport: stub, limits: { _ in RequestLimits(timeoutMs: 20_000, idleMs: 150) })
        let error = await #expect(throws: AiError.self) {
            _ = try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .timeout)
        #expect(error?.detail.contains("stopped sending") == true)
    }

    @Test func aModelThatMayReasonIsGivenLongerSilences() async throws {
        final class Seen: @unchecked Sendable { let lock = NSLock(); var idle: [Int] = [] }
        let seen = Seen()
        let client = AiClient(
            transport: StubTransport { _, _ in .sse(okStream) },
            limits: { limits in seen.lock.withLock { seen.idle.append(limits.idleMs) }; return limits })
        var profile = openAI()
        profile.timeoutMs = 600_000
        profile.reasoningEnabled = false
        _ = try await client.chat(profile: profile, apiKey: "K", request: request(), command: "test")
        profile.reasoningEnabled = true
        _ = try await client.chat(profile: profile, apiKey: "K", request: request(), command: "test")
        // Never longer than the author's own limit.
        profile.timeoutMs = 60_000
        _ = try await client.chat(profile: profile, apiKey: "K", request: request(), command: "test")
        #expect(seen.lock.withLock { seen.idle } == [30_000, 300_000, 60_000])
    }

    @Test func aResponseOverTheLocalLimitIsRefused() async {
        let big = String(repeating: "x", count: 5_000)
        let frames = (0..<20).map { _ in "data: {\"choices\":[{\"delta\":{\"content\":\"\(big)\"}}]}\n\n" }.joined()
        let stub = StubTransport { _, _ in .sse(frames, pieces: 20) }
        let client = AiClient(transport: stub, limits: { _ in RequestLimits(timeoutMs: 20_000, maxResponseBytes: 30_000) })
        let error = await #expect(throws: AiError.self) {
            _ = try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .responseTooLarge)
    }

    @Test func aFrameThatNeverEndsIsRefused() async {
        let stub = StubTransport { _, _ in .sse("data: " + String(repeating: "y", count: 4_000), pieces: 4) }
        let client = AiClient(transport: stub, limits: { _ in RequestLimits(timeoutMs: 20_000, maxFrameBytes: 1_000) })
        let error = await #expect(throws: AiError.self) {
            _ = try await client.chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .responseTooLarge)
    }

    @Test func aContentLengthOverTheLimitIsRefusedBeforeReading() async {
        let stub = StubTransport { _, _ in StubTransport.Reply(headers: ["content-type": "text/event-stream", "content-length": "99999999"], chunks: [Data("x".utf8)]) }
        let error = await #expect(throws: AiError.self) {
            _ = try await AiClient(transport: stub).chat(profile: openAI(), apiKey: key, request: request(), command: "test")
        }
        #expect(error?.code == .responseTooLarge)
    }

    @Test func theConnectionTestReportsTheModelAndUsesTheProbe() async throws {
        let stub = StubTransport { plan, _ in .json("{\"model\":\"gpt-5-2025\"}") }
        let result = try await AiClient(transport: stub).testConnection(profile: openAI(), apiKey: key)
        #expect(result.model == "gpt-5-2025")
        #expect(result.latencyMs >= 0)
        #expect(stub.requests.map(\.command) == ["ai.testConnection"])
        #expect(stub.requests[0].plan.body!.contains("\"max_tokens\":4"))
        let failing = StubTransport { _, _ in .json("{}", status: 401) }
        let error = await #expect(throws: AiError.self) { _ = try await AiClient(transport: failing).testConnection(profile: openAI(), apiKey: key) }
        #expect(error?.code == .unauthorized)
    }

    @Test func listsModelsSorted() async throws {
        let stub = StubTransport { _, _ in .json("{\"data\":[{\"id\":\"b\"},{\"id\":\"a\"}]}") }
        #expect(try await AiClient(transport: stub).listModels(profile: openAI(), apiKey: key) == ["a", "b"])
    }

    @Test func aStoredKeyOnlyGoesToItsOwnOrigin() throws {
        let stored = openAI()
        var moved = stored
        moved.baseUrl = "https://evil.example"
        #expect(try authorizeAiProfile(requested: stored, stored: stored, storedKey: "K", keyOverride: nil) == "K")
        #expect(throws: AiOriginError.self) { try authorizeAiProfile(requested: moved, stored: stored, storedKey: "K", keyOverride: nil) }
        #expect(try authorizeAiProfile(requested: moved, stored: stored, storedKey: "K", keyOverride: "typed") == "typed")
        var path = stored
        path.baseUrl = "http://stub.invalid/v1"
        #expect(try authorizeAiProfile(requested: path, stored: stored, storedKey: "K", keyOverride: nil) == "K")
    }

    @Test func noKeyAppearsInAnyPlanOutsideItsHeaderOrInAnError() async throws {
        let plans = try Wire.load("plans").arrayValue!
        for item in plans {
            let o = item.objectValue!["plan"]!.objectValue!
            let leaked = (o["url"]!.stringValue! + (o["bodyText"]?.stringValue ?? "")).contains("TEST-KEY")
            #expect(leaked == false)
        }
        // An error built from an endpoint answer never carries the key the request had.
        let stub = StubTransport { plan, _ in .json("{\"error\":\"bad\"}", status: 500) }
        let error = await #expect(throws: AiError.self) { _ = try await AiClient(transport: stub).chat(profile: openAI(), apiKey: key, request: request(), command: "test") }
        let errorLeaks = (error?.detail ?? "").contains("TEST-KEY")
        #expect(errorLeaks == false)
    }
}
