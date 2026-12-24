import FountainCore
import Foundation

// Local safety limits, the guard that enforces them, the errors, and the stream reader
// (src/shared/ai/limits.ts, src/main/ai/guard.ts, stream.ts).

public struct RequestLimits: Sendable, Equatable {
    /// Wall-clock limit covering connect, headers and the whole body.
    public var deadlineMs: Int
    /// Reset whenever network progress or a parsed frame arrives.
    public var idleMs: Int
    public var maxResponseBytes: Int
    public var maxFrameBytes: Int
    public var maxContentChars: Int

    public static let idleCapMs = 30_000
    /// While a model may reason: many services send nothing at all until the answer starts.
    public static let reasoningIdleCapMs = 300_000
    public static let defaultMaxResponseBytes = 2 * 1024 * 1024
    public static let defaultMaxFrameBytes = 512 * 1024
    public static let defaultMaxContentChars = 1_000_000

    /// `aiRequestLimits(timeoutMs, overrides)`.
    public init(
        timeoutMs: Int, deadlineMs: Int? = nil, idleMs: Int? = nil, maxResponseBytes: Int? = nil, maxFrameBytes: Int? = nil,
        maxContentChars: Int? = nil
    ) {
        let deadline = max(1, deadlineMs ?? timeoutMs)
        self.deadlineMs = deadline
        self.idleMs = idleMs ?? min(Self.idleCapMs, deadline)
        self.maxResponseBytes = maxResponseBytes ?? Self.defaultMaxResponseBytes
        self.maxFrameBytes = maxFrameBytes ?? Self.defaultMaxFrameBytes
        self.maxContentChars = maxContentChars ?? Self.defaultMaxContentChars
    }
}

public enum AiErrorCode: String, Sendable, CaseIterable {
    case unauthorized, rateLimit, timeout, contextLength, emptyResponse, network, invalidRequest, cancelled, responseTooLarge, unknown
    /// The stream ended before the provider said the answer was whole.
    case truncated
    // The ChatGPT plan: limit reached, session over, permission missing, account or policy excluded, temporary,
    // refused, or no way of paying chosen for OpenAI.
    case usageLimit, planSignIn, planNotEnabled, planNotEligible, planUnavailable, planRefused, openAINotSetUp, planClient
}

/// An error the assistant reports. `code` is what the interface localizes; `detail` is the English text of the
/// TypeScript build, or the endpoint's own words for `invalidRequest` / `unknown`. A key never appears in either.
public struct AiError: Error, Equatable, Sendable {
    public var code: AiErrorCode
    public var detail: String
    public init(_ code: AiErrorCode, _ detail: String = "") {
        self.code = code
        self.detail = detail
    }
}

enum GuardReason: Sendable { case deadline, idle, responseTooLarge, frameTooLarge }

struct GuardFailure: Error, Sendable {
    var reason: GuardReason
    var code: AiErrorCode { reason == .deadline || reason == .idle ? .timeout : .responseTooLarge }
    var message: String {
        switch reason {
        case .deadline: "The endpoint did not finish before the timeout."
        case .idle: "The endpoint stopped sending data before the timeout."
        default: "The endpoint response exceeded the local size limit."
        }
    }
}

/// Owns the deadline and idle timers and the byte counters of one exchange. The first failure wins and aborts
/// the exchange through `cancel`.
final class RequestGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let limits: RequestLimits
    private var deadline: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var bytes = 0
    private var chars = 0
    private var disposed = false
    private var failure_: GuardFailure?
    private var cancel: (@Sendable () -> Void)?

    init(limits: RequestLimits) {
        self.limits = limits
        let ms = limits.deadlineMs
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            if !Task.isCancelled { self?.fail(.deadline) }
        }
        armIdle()
    }

    var failure: GuardFailure? { lock.lock(); defer { lock.unlock() }; return failure_ }

    func attach(cancel: @escaping @Sendable () -> Void) {
        lock.lock(); self.cancel = cancel; let failed = failure_ != nil; lock.unlock()
        if failed { cancel() }
    }

    func noteNetworkProgress(_ byteCount: Int = 0) {
        lock.lock()
        if disposed || failure_ != nil { lock.unlock(); return }
        bytes += byteCount
        let over = bytes > limits.maxResponseBytes
        lock.unlock()
        if over { fail(.responseTooLarge); return }
        armIdle()
    }

    func noteContentChars(_ count: Int) {
        guard count > 0 else { return }
        lock.lock()
        if disposed || failure_ != nil { lock.unlock(); return }
        chars += count
        let over = chars > limits.maxContentChars
        lock.unlock()
        if over { fail(.responseTooLarge) }
    }

    func checkIncompleteBuffer(_ byteCount: Int) {
        if byteCount > limits.maxFrameBytes { fail(.frameTooLarge) }
    }

    func throwIfAborted() throws {
        if let f = failure { throw f }
        try Task.checkCancellation()
    }

    func dispose() {
        lock.lock()
        disposed = true
        let tasks = [deadline, idle]
        deadline = nil; idle = nil
        lock.unlock()
        tasks.forEach { $0?.cancel() }
    }

    private func armIdle() {
        lock.lock()
        if disposed || failure_ != nil { lock.unlock(); return }
        idle?.cancel()
        let ms = limits.idleMs
        idle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            if !Task.isCancelled { self?.fail(.idle) }
        }
        lock.unlock()
    }

    private func fail(_ reason: GuardReason) {
        lock.lock()
        if disposed || failure_ != nil { lock.unlock(); return }
        failure_ = GuardFailure(reason: reason)
        let cancel = self.cancel
        let tasks = [deadline, idle]
        lock.unlock()
        tasks.forEach { $0?.cancel() }
        cancel?()
    }
}

/// An HTTP answer that was not a success: the status and (at most 20 000 characters of) its body.
struct HttpError: Error { var status: Int; var body: String }

// MARK: Reading a response (stream.ts)

struct StreamOutcome: Sendable {
    var contentReceived = false
    var reasoningReceived = false
    var error: String?
    var errorCode: String?
    var completed = false
}

private func assertContentLength(_ response: TransportResponse, _ limit: Int) throws {
    if let raw = response.headers["content-length"], let n = Double(raw), n.isFinite, n > Double(limit) {
        throw GuardFailure(reason: .responseTooLarge)
    }
}

/// `readResponseText`: the whole body as text, with the network and content caps of the guard.
func readResponseText(_ response: TransportResponse, _ guardian: RequestGuard, _ limits: RequestLimits, countTowardContent: Bool = true) async throws -> String {
    try assertContentLength(response, limits.maxResponseBytes)
    try guardian.throwIfAborted()
    var data = Data()
    do {
        for try await chunk in response.body {
            try guardian.throwIfAborted()
            guard !chunk.isEmpty else { continue }
            guardian.noteNetworkProgress(chunk.count)
            data.append(chunk)
            // A UTF-8 character is at most 3 bytes per UTF-16 unit, so this can never reject what the exact check accepts.
            if data.count > limits.maxContentChars * 3 { throw GuardFailure(reason: .responseTooLarge) }
            try guardian.throwIfAborted()
        }
    } catch {
        if let f = guardian.failure { throw f }
        throw error
    }
    let text = String(decoding: data, as: UTF8.self)
    if text.utf16.count > limits.maxContentChars { throw GuardFailure(reason: .responseTooLarge) }
    if countTowardContent { guardian.noteContentChars(text.utf16.count) }
    try guardian.throwIfAborted()
    return text
}

private func jsTrimStart(_ s: Substring) -> Substring { s.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" }) }

/// Decodes a provider stream. Server-sent events are accumulated per event and flushed on the blank separator
/// line; newline-delimited JSON is one complete object per line. A server that ignored `stream` answers with one
/// JSON body, read as a single frame.
func readProviderStream(
    _ response: TransportResponse, framing: Framing, parseFrame: (String) -> StreamFrame, onChunk: (String) -> Void,
    onReasoning: () -> Void, guardian: RequestGuard, limits: RequestLimits
) async throws -> StreamOutcome {
    var outcome = StreamOutcome()
    func accept(_ data: String) throws {
        guardian.noteNetworkProgress(0)
        let frame = parseFrame(data)
        if let e = frame.error, outcome.error == nil { outcome.error = e; outcome.errorCode = frame.errorCode }
        if frame.completed { outcome.completed = true }
        if frame.reasoning && !outcome.reasoningReceived { outcome.reasoningReceived = true; onReasoning() }
        if !frame.content.isEmpty {
            outcome.contentReceived = true
            guardian.noteContentChars(frame.content.utf16.count)
            try guardian.throwIfAborted()
            onChunk(frame.content)
        }
    }

    try assertContentLength(response, limits.maxResponseBytes)
    if framing == .sse && !(response.headers["content-type"] ?? "").contains("text/event-stream") {
        let text = try await readResponseText(response, guardian, limits)
        let frame = parseFrame(text)
        if let e = frame.error, outcome.error == nil { outcome.error = e }
        if frame.reasoning && !outcome.reasoningReceived { outcome.reasoningReceived = true; onReasoning() }
        if !frame.content.isEmpty {
            outcome.contentReceived = true
            try guardian.throwIfAborted()
            onChunk(frame.content)
        }
        return outcome
    }

    var buffer = Data()
    var dataLines: [String] = []
    /// True once `[DONE]` closed the stream.
    func flushEvent() throws -> Bool {
        if dataLines.isEmpty { return false }
        let data = dataLines.joined(separator: "\n")
        dataLines = []
        if data == "[DONE]" { return true }
        try accept(data)
        return false
    }
    func process(_ line: Data) throws -> Bool {
        let text = String(decoding: line, as: UTF8.self)
        if framing == .ndjson {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try accept(text) }
        } else if text.isEmpty {
            if try flushEvent() { return true }
        } else if text.hasPrefix("data:") {
            dataLines.append(String(jsTrimStart(text.dropFirst(5))))
            guardian.checkIncompleteBuffer(dataLines.reduce(0) { $0 + $1.utf8.count + 1 })
        }
        try guardian.throwIfAborted()
        return false
    }

    do {
        for try await chunk in response.body {
            try guardian.throwIfAborted()
            if !chunk.isEmpty { guardian.noteNetworkProgress(chunk.count) }
            buffer.append(chunk)
            guardian.checkIncompleteBuffer(buffer.count)
            try guardian.throwIfAborted()
            while let newline = buffer.firstIndex(of: 0x0A) {
                var line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if line.last == 0x0D { line = line.dropLast() }
                if try process(Data(line)) { return outcome }
            }
            guardian.checkIncompleteBuffer(buffer.count)
        }
        // End of stream: the last line may lack its newline; an unterminated event is flushed.
        if !buffer.isEmpty {
            var line = buffer
            if line.last == 0x0D { line = line.dropLast() }
            if try process(Data(line)) { return outcome }
        }
        if framing == .sse { _ = try flushEvent() }
        return outcome
    } catch {
        if let f = guardian.failure { throw f }
        throw error
    }
}
