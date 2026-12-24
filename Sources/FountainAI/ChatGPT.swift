import CryptoKit
import FountainCore
import Foundation
import Security

// Sign in with ChatGPT for open source apps: the ONE place that names the programme's endpoints, scopes and client
// identifier (OpenAI's documentation, "Sign in with ChatGPT > ChatGPT plan usage"). A public client with PKCE:
// no client secret, no partner key, no server of ours.

public enum ChatGPT {
    public static let issuer = "https://auth.openai.com"
    public static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    public static let tokenURL = "https://auth.openai.com/api/accounts/oauth/token"
    public static let jwksURL = "https://auth.openai.com/.well-known/jwks.json"
    /// Read at sign-out for `revocation_endpoint`.
    public static let discoveryURL = "https://auth.openai.com/.well-known/openid-configuration"
    /// The `resource` of the grant and the only API origin an access token is sent to.
    public static let apiBase = "https://api.openai.com/v1"
    public static let modelsURL = apiBase + "/models"
    public static let responsesURL = apiBase + "/responses"
    public static let usageURL = "https://chatgpt.com/settings/usage"
    /// The first registration's entry point. The callback returns the client ID issued to this user; that one is kept.
    public static let registrationClientID = "dynamic_agent_client"
    /// `agent_name_hint`: the app's own name.
    public static let appName = "Fountain Studio"
    public static let planScope = "chatgpt.tokens.use.direct"
    public static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    /// Fixed; only the port of the loopback redirect may vary.
    public static let redirectPath = "/auth/callback"
    /// ID tokens are RS256.
    static let idTokenAlgorithm = "RS256"
    static let clockSkew: TimeInterval = 5

    public enum Command {
        public static let signIn = "chatgpt.signIn"
        public static let refresh = "chatgpt.refresh"
        public static let signOut = "chatgpt.signOut"
        public static let models = "chatgpt.models"
    }
}

/// What can go wrong with the account. No case carries a token or a server's text.
public enum ChatGPTError: Error, Equatable, Sendable {
    /// The author declined in the browser.
    case denied
    /// The browser answered with another OAuth error, or an answer that cannot be used.
    case refused
    /// No valid answer came back in time.
    case timedOut
    case cancelled
    /// A new registration came back without the client ID issued for it, or with another one than the saved one.
    case incomplete
    /// The code could not be exchanged.
    case exchangeFailed
    /// The ID token did not verify.
    case identity(IdentityFailure)
    /// The sign-in returned another account than the one this Mac is registered for.
    case otherAccount
    case network
    /// The Keychain refused to read, write or remove the credentials.
    case storage
    /// OpenAI does not accept the client ID issued to this installation (`invalid_client`).
    case clientRejected
    case listener
    case browser
    /// Not signed in.
    case signedOut
    /// The session is over (revoked, expired, reused): sign in again.
    case sessionEnded
    /// Signed in without the permission to use the plan.
    case planNotEnabled
}

public enum IdentityFailure: Equatable, Sendable { case format, algorithm, key, signature, issuer, audience, expired, nonce, subject }

// MARK: Records

/// What stays after signing out: the host's opaque ID and the registration issued for this account. No token.
struct ChatGPTRegistration: Codable, Equatable, Sendable {
    var hostID: String
    var clientID: String?
    var subject: String?
    var email: String?
}

/// The one record that holds tokens. It is only ever written to the Keychain, and it never prints them.
struct ChatGPTTokens: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var clientID: String
    var subject: String
    var email: String?
    var idToken: String
    var accessToken: String
    var refreshToken: String?
    /// Seconds since 1970.
    var expiresAt: Double
    var scopes: [String]

    var planEnabled: Bool { scopes.contains(ChatGPT.planScope) }
    var description: String { "ChatGPTTokens(redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

// MARK: Random, PKCE, encodings

func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func base64URLDecode(_ text: String) -> Data? {
    var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while s.count % 4 != 0 { s += "=" }
    return Data(base64Encoded: s)
}

/// 32 bytes from the system's secure generator.
func secureRandomToken() throws -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw ChatGPTError.listener }
    return base64URL(Data(bytes))
}

func pkceChallenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

/// RFC 3986 unreserved characters stay; everything else is percent-encoded (query strings and form bodies).
func urlEncoded(_ pairs: [(String, String)]) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
    return pairs.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&")
}
