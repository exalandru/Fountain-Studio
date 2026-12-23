import Darwin
import Foundation

// The browser's way back: a socket bound to 127.0.0.1 ONLY, on a port the system chooses, open for the duration of
// one sign-in attempt and no longer than its time limit. It accepts one valid callback (GET on the redirect path
// with the attempt's state) and refuses everything else. The pages it answers are fixed text: nothing of the
// request is ever written back.

/// The fixed, already localised texts of the three pages.
public struct CallbackPages: Sendable {
    public var received: String
    public var declined: String
    public var refused: String
    public init(received: String, declined: String, refused: String) {
        self.received = received
        self.declined = declined
        self.refused = refused
    }
}

public final class LoopbackListener: @unchecked Sendable {
    public let port: UInt16
    private let server: Int32
    private let path: String
    private let lock = NSLock()
    private var state = ""
    private var accepted: [String: String]?
    private var closing = false
    private var started = false
    private static let maxRequestBytes = 16 * 1024

    public var redirectURI: String { "http://127.0.0.1:\(port)\(path)" }

    public init(path: String = ChatGPT.redirectPath) throws {
        self.path = path
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ChatGPTError.listener }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        guard bound else {
            close(fd)
            throw ChatGPTError.listener
        }
        server = fd
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { if !started { close(server) } }

    /// The address the socket is bound to, for tests.
    var boundAddress: String {
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &size) }
        }
        return String(cString: inet_ntoa(address.sin_addr))
    }

    /// The query of the one valid callback. The socket is closed when this returns or throws. Callable once.
    public func callback(state: String, pages: CallbackPages, timeout: Duration) async throws -> [String: String] {
        let again = lock.withLock {
            let again = started
            started = true
            self.state = state
            return again
        }
        guard !again, !state.isEmpty else { throw ChatGPTError.listener }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let thread = Thread { [self] in
                    let deadline = ContinuousClock.now + timeout
                    serve(pages: pages, deadline: deadline)
                    close(server)
                    lock.lock()
                    let result = accepted
                    let cancelled = closing
                    lock.unlock()
                    if let result {
                        continuation.resume(returning: result)
                    } else {
                        continuation.resume(throwing: cancelled ? ChatGPTError.cancelled : ChatGPTError.timedOut)
                    }
                }
                thread.name = "chatgpt.callback"
                thread.start()
            }
        } onCancel: {
            stop()
        }
    }

    public func stop() {
        lock.lock(); closing = true; lock.unlock()
    }

    private var finished: Bool {
        lock.lock(); defer { lock.unlock() }; return closing || accepted != nil
    }

    private func serve(pages: CallbackPages, deadline: ContinuousClock.Instant) {
        while !finished && ContinuousClock.now < deadline {
            var poller = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 50) > 0 else { continue }
            let client = accept(server, nil, nil)
            guard client >= 0 else { continue }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var limit = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            // One thread per connection: a browser may open one it never writes to.
            DispatchQueue.global(qos: .userInitiated).async { [self] in handle(client, pages: pages) }
        }
    }

    private func handle(_ client: Int32, pages: CallbackPages) {
        defer { close(client) }
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil {
            let count = recv(client, &buffer, buffer.count, 0)
            if count <= 0 || request.count + count > Self.maxRequestBytes { return }
            request.append(contentsOf: buffer[0..<count])
        }
        guard let query = validQuery(String(decoding: request, as: UTF8.self)) else {
            respond(client, status: "400 Bad Request", text: pages.refused)
            return
        }
        lock.lock()
        let first = accepted == nil && !closing
        // Answered before the attempt is told: the browser has its page when the socket closes.
        if first { respond(client, status: "200 OK", text: query["error"] == nil ? pages.received : pages.declined) }
        if first { accepted = query }
        lock.unlock()
        if !first { respond(client, status: "400 Bad Request", text: pages.refused) }
    }

    /// The parameters of a request that is the callback of THIS attempt, else nil.
    private func validQuery(_ request: String) -> [String: String]? {
        let lines = request.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard first.count == 3, first[0] == "GET", first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/") else { return nil }
        // Another name for this machine is another origin (DNS rebinding).
        let hosts = lines.filter { $0.lowercased().hasPrefix("host:") }.map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }
        guard hosts == ["127.0.0.1:\(port)"], let url = URLComponents(string: "http://127.0.0.1\(first[1])"), url.path == path else { return nil }
        var query: [String: String] = [:]
        for item in url.queryItems ?? [] {
            guard query[item.name] == nil else { return nil }
            query[item.name] = item.value ?? ""
        }
        lock.lock(); let expected = state; lock.unlock()
        guard query["state"] == expected, query["code"]?.isEmpty == false || query["error"]?.isEmpty == false else { return nil }
        return query
    }

    private func respond(_ client: Int32, status: String, text: String) {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let body = "<!doctype html><meta charset=\"utf-8\"><title>\(ChatGPT.appName)</title><p>\(escaped)</p>"
        let response = """
            HTTP/1.1 \(status)\r
            Content-Type: text/html; charset=utf-8\r
            Content-Length: \(body.utf8.count)\r
            Cache-Control: no-store\r
            Referrer-Policy: no-referrer\r
            Content-Security-Policy: default-src 'none'\r
            Connection: close\r
            \r
            \(body)
            """
        response.utf8CString.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            var sent = 0
            while sent < pointer.count - 1 {
                let n = send(client, base + sent, pointer.count - 1 - sent, 0)
                if n <= 0 { return }
                sent += n
            }
        }
    }
}
