import Foundation

// An in-process transport that replays wire samples. It is what every test and every capture uses: nothing in
// it can reach a network, and it records every request it was asked to send.

public final class StubTransport: AiTransport, @unchecked Sendable {
    public struct Reply: Sendable {
        public var status: Int
        public var headers: [String: String]
        public var chunks: [Data]
        /// Pause before each chunk.
        public var delayMs: Int
        /// The stream fails with this error after its chunks instead of finishing.
        public var failure: URLError.Code?
        /// Never answers: the head is not delivered until the task is cancelled.
        public var hangs: Bool

        public init(status: Int = 200, headers: [String: String] = [:], chunks: [Data] = [], delayMs: Int = 0, failure: URLError.Code? = nil, hangs: Bool = false) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
            self.delayMs = delayMs
            self.failure = failure
            self.hangs = hangs
        }

        /// A server-sent-events answer, split into `pieces` chunks at arbitrary byte positions.
        public static func sse(_ text: String, pieces: Int = 1, delayMs: Int = 0) -> Reply {
            Reply(headers: ["content-type": "text/event-stream"], chunks: split(Data(text.utf8), pieces), delayMs: delayMs)
        }
        public static func ndjson(_ text: String, pieces: Int = 1, delayMs: Int = 0) -> Reply {
            Reply(headers: ["content-type": "application/x-ndjson"], chunks: split(Data(text.utf8), pieces), delayMs: delayMs)
        }
        public static func json(_ text: String, status: Int = 200) -> Reply {
            Reply(status: status, headers: ["content-type": "application/json"], chunks: [Data(text.utf8)])
        }
        static func split(_ data: Data, _ pieces: Int) -> [Data] {
            guard pieces > 1, data.count > pieces else { return [data] }
            let size = (data.count + pieces - 1) / pieces
            return stride(from: 0, to: data.count, by: size).map { data.subdata(in: $0..<min($0 + size, data.count)) }
        }
    }

    public struct Recorded: Sendable { public var plan: RequestPlan; public var command: String }

    private let handler: @Sendable (RequestPlan, Int) -> Reply
    private let lock = NSLock()
    private var log: [Recorded] = []

    /// `handler` gets the request and its 0-based index.
    public init(_ handler: @escaping @Sendable (RequestPlan, Int) -> Reply) { self.handler = handler }

    public var requests: [Recorded] { lock.lock(); defer { lock.unlock() }; return log }

    private func record(_ plan: RequestPlan, _ command: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        log.append(Recorded(plan: plan, command: command))
        return log.count - 1
    }

    public func send(_ plan: RequestPlan, command: String) async throws -> TransportResponse {
        let index = record(plan, command)
        let reply = handler(plan, index)
        if reply.hangs {
            // Waits for cancellation (the guard's, or the caller's).
            while !Task.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
            throw URLError(.cancelled)
        }
        var headers: [String: String] = [:]
        for (k, v) in reply.headers { headers[k.lowercased()] = v }
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task {
            for chunk in reply.chunks {
                if reply.delayMs > 0 { try? await Task.sleep(for: .milliseconds(reply.delayMs)) }
                if Task.isCancelled { return }
                continuation.yield(chunk)
            }
            if let failure = reply.failure { continuation.finish(throwing: URLError(failure)) } else { continuation.finish() }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return TransportResponse(status: reply.status, headers: headers, body: stream)
    }
}
