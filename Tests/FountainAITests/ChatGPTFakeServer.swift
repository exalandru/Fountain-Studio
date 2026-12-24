import CryptoKit
import Darwin
import FountainCore
import Foundation
import Security

@testable import FountainAI

// A fake authorization server and API, in process (no request leaves), plus a fake browser that goes back to the
// REAL loopback listener over 127.0.0.1. Nothing here contacts OpenAI.

final class RecordingKeyStore: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    var failWrites = false
    var failReads = false
    var failDeletes = false
    func read(account: String) throws -> String? {
        if failReads { throw KeychainError(status: -2) }
        return lock.withLock { items[account] }
    }
    func write(_ key: String, account: String) throws {
        if failWrites { throw KeychainError(status: -1) }
        lock.withLock { items[account] = key }
    }
    func delete(account: String) throws {
        if failDeletes { throw KeychainError(status: -3) }
        lock.withLock { items[account] = nil }
    }
    var all: [String: String] { lock.withLock { items } }
}

/// One HTTP request to the loopback listener, as raw bytes.
func loopback(port: UInt16, target: String, method: String = "GET", host: String? = nil) async -> (status: Int, body: String)? {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
            guard connected else { return continuation.resume(returning: nil) }
            let request = "\(method) \(target) HTTP/1.1\r\nHost: \(host ?? "127.0.0.1:\(port)")\r\n\r\n"
            _ = request.utf8CString.withUnsafeBufferPointer { send(fd, $0.baseAddress, $0.count - 1, 0) }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let n = recv(fd, &buffer, buffer.count, 0)
                if n <= 0 { break }
                data.append(contentsOf: buffer[0..<n])
            }
            let text = String(decoding: data, as: UTF8.self)
            let status = Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0
            continuation.resume(returning: (status, text))
        }
    }
}

func formFields(_ body: String?) -> [String: String] {
    var out: [String: String] = [:]
    for pair in (body ?? "").split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { String($0).removingPercentEncoding ?? "" }
        out[parts[0]] = parts.count > 1 ? parts[1] : ""
    }
    return out
}

final class FakeOpenAI: AiTransport, @unchecked Sendable {
    enum Browser { case approve, deny, wrongState, silent }
    enum IDFlaw { case none, nonce, signature, audience, issuer, expired, algorithmNone, algorithmHMAC, unknownKey, otherSubject }
    enum RefreshAnswer { case rotate, reject(String), unavailable, offline }

    // Behaviour, set by each test before it acts.
    var browser = Browser.approve
    var flaw = IDFlaw.none
    var grantedScopes = ChatGPT.scopes
    var expiresIn = 3_600
    var refreshAnswer = RefreshAnswer.rotate
    var revokeStatus = 200
    var offline = false
    /// Answers to `POST /v1/responses`, in order; the last one repeats.
    var responses: [StubTransport.Reply] = [FakeOpenAI.answer("OK")]
    var onResponsesRequest: (@Sendable (RequestPlan) -> Void)?
    var refreshDelayMs = 0
    /// The error code exchanges of an authorization code are refused with.
    var rejectsCode: String?

    let issuedClientID = "oaiapp_TEST"
    private let lock = NSLock()
    private var log: [(plan: RequestPlan, command: String)] = []
    private(set) var authorizeQueries: [[String: String]] = []
    private(set) var pages: [String] = []
    private(set) var accessTokens: [String] = []
    private(set) var refreshTokens: [String] = []
    private(set) var idTokens: [String] = []
    private var codes: [String: [String: String]] = [:]
    private var currentRefresh = ""
    private var responded = 0
    private let privateKey: SecKey
    private let jwk: String

    init() {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2_048]
        privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, nil)!
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(privateKey)!, nil)! as Data
        // PKCS #1: SEQUENCE { INTEGER n, INTEGER e }.
        var bytes = ArraySlice(der)
        func take() -> ArraySlice<UInt8> {
            bytes = bytes.dropFirst()
            var length = Int(bytes.removeFirst())
            if length & 0x80 != 0 {
                let count = length & 0x7f
                length = bytes.prefix(count).reduce(0) { $0 << 8 | Int($1) }
                bytes = bytes.dropFirst(count)
            }
            return bytes.prefix(length)
        }
        bytes = take()
        let n = take()
        bytes = bytes.dropFirst(n.count)
        let e = take()
        jwk = "{\"keys\":[{\"kty\":\"RSA\",\"kid\":\"k1\",\"use\":\"sig\",\"alg\":\"RS256\",\"n\":\"\(base64URL(Data(n.drop { $0 == 0 })))\",\"e\":\"\(base64URL(Data(e)))\"}]}"
    }

    var requests: [(plan: RequestPlan, command: String)] { lock.withLock { log } }
    func requests(to url: String) -> [RequestPlan] { requests.map(\.plan).filter { $0.url == url } }

    // MARK: Browser

    /// What the system browser would do: authorize, then follow the redirect to the loopback listener.
    var openBrowser: @Sendable (URL) async -> Bool {
        { [self] url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var query: [String: String] = [:]
            for item in items { query[item.name] = item.value ?? "" }
            let code = "code-" + UUID().uuidString
            lock.withLock {
                authorizeQueries.append(query)
                codes[code] = query
            }
            guard let redirect = URLComponents(string: query["redirect_uri"] ?? ""), let port = redirect.port else { return false }
            if case .silent = browser { return true }
            var back: [(String, String)] = []
            switch browser {
            case .deny: back = [("error", "access_denied"), ("state", query["state"] ?? "")]
            case .wrongState: back = [("code", code), ("state", "forged-state"), ("client_id", issuedClientID)]
            default:
                back = [("code", code), ("state", query["state"] ?? "")]
                if query["client_id"] == ChatGPT.registrationClientID { back.append(("client_id", issuedClientID)) }
            }
            let target = redirect.path + "?" + urlEncoded(back)
            Task {
                let answer = await loopback(port: UInt16(port), target: target)
                self.lock.withLock { self.pages.append(answer?.body ?? "") }
            }
            return true
        }
    }

    // MARK: Tokens

    private func sign(_ claims: String, header: String) -> String {
        let head = base64URL(Data(header.utf8)), body = base64URL(Data(claims.utf8))
        let input = Data((head + "." + body).utf8)
        switch flaw {
        case .algorithmNone: return head + "." + body + "."
        case .algorithmHMAC:
            let mac = HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: Data("secret".utf8)))
            return head + "." + body + "." + base64URL(Data(mac))
        default: break
        }
        var signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, input as CFData, nil)! as Data
        if case .signature = flaw { signature[10] ^= 0x01 }
        return head + "." + body + "." + base64URL(signature)
    }

    func idToken(nonce: String, clientID: String) -> String {
        var issuer = ChatGPT.issuer, audience = clientID, sent = nonce, subject = "user-1", alg = "RS256", kid = "k1"
        var expiry = Int(Date().timeIntervalSince1970) + 600
        switch flaw {
        case .nonce: sent = "another-nonce"
        case .audience: audience = "oaiapp_SOMEONE_ELSE"
        case .issuer: issuer = "https://auth.example.com"
        case .expired: expiry -= 3_600
        case .algorithmNone: alg = "none"
        case .algorithmHMAC: alg = "HS256"
        case .unknownKey: kid = "k9"
        case .otherSubject: subject = "user-2"
        default: break
        }
        let claims =
            "{\"iss\":\"\(issuer)\",\"aud\":\"\(audience)\",\"sub\":\"\(subject)\",\"email\":\"writer@example.com\",\"nonce\":\"\(sent)\",\"iat\":\(Int(Date().timeIntervalSince1970)),\"exp\":\(expiry)}"
        return sign(claims, header: "{\"alg\":\"\(alg)\",\"kid\":\"\(kid)\",\"typ\":\"JWT\"}")
    }

    private func issue(scope: String, idToken: String?) -> StubTransport.Reply {
        let access = "ACCESS-\(UUID().uuidString)", refresh = "REFRESH-\(UUID().uuidString)"
        lock.withLock {
            accessTokens.append(access)
            refreshTokens.append(refresh)
            currentRefresh = refresh
            if let idToken { idTokens.append(idToken) }
        }
        let id = idToken.map { "\"id_token\":\"\($0)\"," } ?? ""
        return .json("{\(id)\"access_token\":\"\(access)\",\"refresh_token\":\"\(refresh)\",\"token_type\":\"Bearer\",\"expires_in\":\(expiresIn),\"scope\":\"\(scope)\"}")
    }

    private func token(_ plan: RequestPlan) throws -> StubTransport.Reply {
        let form = formFields(plan.body)
        let invalid = StubTransport.Reply.json("{\"error\":\"invalid_grant\"}", status: 400)
        if form["client_secret"] != nil || form["resource"] != ChatGPT.apiBase || form["client_id"] != issuedClientID { return invalid }
        if form["grant_type"] == "authorization_code" {
            if let rejectsCode { return .json("{\"error\":\"\(rejectsCode)\"}", status: 400) }
            guard let query = lock.withLock({ codes.removeValue(forKey: form["code"] ?? "") }),
                query["redirect_uri"] == form["redirect_uri"], let verifier = form["code_verifier"],
                pkceChallenge(verifier) == query["code_challenge"]
            else { return invalid }
            return issue(scope: grantedScopes, idToken: idToken(nonce: query["nonce"] ?? "", clientID: issuedClientID))
        }
        guard form["grant_type"] == "refresh_token", form["scope"] == nil else { return invalid }
        switch refreshAnswer {
        case .offline: throw URLError(.notConnectedToInternet)
        case .unavailable: return .json("{}", status: 503)
        case .reject(let code): return .json("{\"error\":{\"code\":\"\(code)\"}}", status: 400)
        case .rotate:
            guard form["refresh_token"] == lock.withLock({ currentRefresh }) else {
                return .json("{\"error\":{\"code\":\"refresh_token_reused\"}}", status: 400)
            }
            return issue(scope: grantedScopes, idToken: nil)
        }
    }

    // MARK: Transport

    static func event(_ json: String) -> String { "data: \(json)\n\n" }

    static func answer(_ text: String, completed: Bool = true) -> StubTransport.Reply {
        var out = event("{\"type\":\"response.created\"}")
        out += event("{\"type\":\"response.output_text.delta\",\"delta\":\(compactJSON(.string(text)))}")
        if completed { out += event("{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}") }
        return .sse(out, pieces: 3)
    }

    func send(_ plan: RequestPlan, command: String) async throws -> TransportResponse {
        lock.withLock { log.append((plan, command)) }
        if offline { throw URLError(.notConnectedToInternet) }
        let reply: StubTransport.Reply
        switch plan.url {
        case ChatGPT.tokenURL:
            if refreshDelayMs > 0 && (plan.body ?? "").contains("grant_type=refresh_token") { try await Task.sleep(for: .milliseconds(refreshDelayMs)) }
            reply = try token(plan)
        case ChatGPT.jwksURL: reply = .json(jwk)
        case ChatGPT.discoveryURL:
            reply = .json("{\"issuer\":\"https://auth.openai.com\",\"revocation_endpoint\":\"https://auth.openai.com/test/revoke\"}")
        case "https://auth.openai.com/test/revoke": reply = StubTransport.Reply(status: revokeStatus)
        case ChatGPT.modelsURL:
            reply = .json(
                "{\"models\":[{\"slug\":\"gpt-6.2-sol\",\"display_name\":\"GPT-6.2 Sol\",\"visibility\":\"list\"},{\"slug\":\"hidden\",\"display_name\":\"Hidden\",\"visibility\":\"hide\"},{\"slug\":\"gpt-6.1-sol\",\"display_name\":\"GPT-6.1 Sol\",\"visibility\":\"list\"}]}")
        case ChatGPT.responsesURL:
            onResponsesRequest?(plan)
            reply = lock.withLock {
                defer { responded += 1 }
                return responses[min(responded, responses.count - 1)]
            }
        default:
            // Any other address is the author's own provider (the API-key path).
            reply = .sse("data: {\"choices\":[{\"delta\":{\"content\":\"from the key\"}}]}\n\ndata: [DONE]\n\n")
        }
        return try await StubTransport { _, _ in reply }.send(plan, command: command)
    }
}
