import Foundation

// The transport: the one place a request leaves the process. An adapter's `RequestPlan` goes in, a status,
// headers and a stream of body chunks come out. Everything above it (guard, degradation, parsing) is
// transport-agnostic, so the tests replace it with a stub and nothing in them can reach a network (I7).

public struct TransportResponse: Sendable {
    public var status: Int
    /// Header names lower-cased.
    public var headers: [String: String]
    public var body: AsyncThrowingStream<Data, Error>

    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, Error>) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public protocol AiTransport: Sendable {
    /// `command` names the author action that caused the request; a transport that cannot attribute a request
    /// to a command must refuse it.
    func send(_ plan: RequestPlan, command: String) async throws -> TransportResponse
}

/// The key of the request property that carries the command (URLProtocol properties never go on the wire).
public let aiCommandPropertyKey = "FountainAI.command"

/// The real transport: URLSession, no redirects followed (a trusted origin must not forward the key to another
/// host), no cache, no cookies, no credentials storage. `protocolClasses` lets tests put a stub protocol in front.
public final class URLSessionTransport: AiTransport, @unchecked Sendable {
    private let session: URLSession
    private let router = Router()

    public init(protocolClasses: [AnyClass]? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        // The client owns the deadline and the idle limit; these only keep a dead socket from living forever.
        configuration.timeoutIntervalForRequest = 3_600
        configuration.timeoutIntervalForResource = 7_200
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        session = URLSession(configuration: configuration, delegate: router, delegateQueue: nil)
    }

    public func send(_ plan: RequestPlan, command: String) async throws -> TransportResponse {
        guard let url = URL(string: plan.url), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = plan.method.rawValue
        for (name, value) in plan.headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body = plan.body { request.httpBody = Data(body.utf8) }
        let marked = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(command, forKey: aiCommandPropertyKey, in: marked)
        let task = session.dataTask(with: marked as URLRequest)
        let router = self.router
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TransportResponse, Error>) in
                router.register(task, head: continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    final class Router: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        /// Tasks whose answer has not started: the continuation that waits for the head.
        private var pending: [Int: CheckedContinuation<TransportResponse, Error>] = [:]
        /// Tasks whose head was delivered: the body stream they feed.
        private var entries: [Int: AsyncThrowingStream<Data, Error>.Continuation] = [:]

        func register(_ task: URLSessionTask, head: CheckedContinuation<TransportResponse, Error>) {
            lock.lock(); defer { lock.unlock() }
            pending[task.taskIdentifier] = head
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            lock.lock()
            let head = pending.removeValue(forKey: dataTask.taskIdentifier)
            lock.unlock()
            guard let head, let http = response as? HTTPURLResponse else {
                head?.resume(throwing: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields { headers[String(describing: k).lowercased()] = String(describing: v) }
            // The head is delivered with a stream that the delegate keeps feeding.
            let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
            lock.lock()
            entries[dataTask.taskIdentifier] = continuation
            lock.unlock()
            continuation.onTermination = { _ in dataTask.cancel() }
            head.resume(returning: TransportResponse(status: http.statusCode, headers: headers, body: stream))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock(); let body = entries[dataTask.taskIdentifier]; lock.unlock()
            body?.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let body = entries.removeValue(forKey: task.taskIdentifier)
            let head = pending.removeValue(forKey: task.taskIdentifier)
            lock.unlock()
            if let body {
                if let error { body.finish(throwing: error) } else { body.finish() }
            } else if let head {
                head.resume(throwing: error ?? URLError(.badServerResponse))
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            // Refused: the 3xx answer itself is delivered and reported as an HTTP error.
            completionHandler(nil)
        }
    }
}
