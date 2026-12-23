import FountainCore
import Foundation
import Security

// ID token validation (documentation "Validate the ID token"): RS256 signature against the published keys, issuer,
// audience (the issued client ID), expiry and the attempt's nonce. Security framework only.

struct ChatGPTIdentity: Equatable, Sendable {
    var subject: String
    var email: String?
}

enum IDTokenVerifier {
    static func verify(_ token: String, jwks: JSONValue, clientID: String, nonce: String, now: Date) throws -> ChatGPTIdentity {
        func fail(_ reason: IdentityFailure) -> ChatGPTError { .identity(reason) }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, token.utf8.count <= 65_536,
            let header = object(parts[0]), let claims = object(parts[1]), let signature = base64URLDecode(parts[2])
        else { throw fail(.format) }
        // The documented algorithm only: `none`, HMAC or anything else is refused before a key is even looked at.
        guard header["alg"]?.stringValue == ChatGPT.idTokenAlgorithm else { throw fail(.algorithm) }
        guard let kid = header["kid"]?.stringValue, !kid.isEmpty else { throw fail(.key) }
        let matching = (jwks.objectValue?["keys"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["kid"]?.stringValue == kid }
        guard matching.count == 1, let jwk = matching.first, jwk["kty"]?.stringValue == "RSA",
            jwk["alg"].map({ $0.stringValue == ChatGPT.idTokenAlgorithm }) ?? true,
            jwk["use"].map({ $0.stringValue == "sig" }) ?? true,
            let n = jwk["n"]?.stringValue.flatMap(base64URLDecode), let e = jwk["e"]?.stringValue.flatMap(base64URLDecode),
            let key = publicKey(modulus: n, exponent: e)
        else { throw fail(.key) }
        guard SecKeyVerifySignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil)
        else { throw fail(.signature) }

        guard claims["iss"]?.stringValue == ChatGPT.issuer else { throw fail(.issuer) }
        let audiences = claims["aud"]?.stringValue.map { [$0] } ?? claims["aud"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard audiences.contains(clientID) else { throw fail(.audience) }
        if audiences.count > 1 || claims["azp"] != nil, claims["azp"]?.stringValue != clientID { throw fail(.audience) }
        let time = now.timeIntervalSince1970
        guard let expiry = claims["exp"]?.numberValue, expiry > time - ChatGPT.clockSkew, claims["iat"]?.numberValue != nil else { throw fail(.expired) }
        if let notBefore = claims["nbf"]?.numberValue, notBefore > time + ChatGPT.clockSkew { throw fail(.expired) }
        guard !nonce.isEmpty, claims["nonce"]?.stringValue == nonce else { throw fail(.nonce) }
        guard let subject = claims["sub"]?.stringValue, !subject.isEmpty else { throw fail(.subject) }
        return ChatGPTIdentity(subject: subject, email: claims["email"]?.stringValue)
    }

    private static func object(_ segment: String) -> OrderedMap<JSONValue>? {
        guard let data = base64URLDecode(segment), let json = try? JSONValue.parse(String(decoding: data, as: UTF8.self)) else { return nil }
        return json.objectValue
    }

    /// PKCS #1 `RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }`.
    private static func publicKey(modulus: Data, exponent: Data) -> SecKey? {
        func length(_ count: Int) -> [UInt8] {
            if count < 128 { return [UInt8(count)] }
            var bytes: [UInt8] = []
            var rest = count
            while rest > 0 { bytes.insert(UInt8(rest & 0xff), at: 0); rest >>= 8 }
            return [0x80 | UInt8(bytes.count)] + bytes
        }
        func integer(_ value: Data) -> [UInt8] {
            var bytes = Array(value.drop { $0 == 0 })
            if (bytes.first ?? 0) & 0x80 != 0 || bytes.isEmpty { bytes.insert(0, at: 0) }
            return [0x02] + length(bytes.count) + bytes
        }
        // 2048 bits at least.
        guard modulus.drop(while: { $0 == 0 }).count >= 256 else { return nil }
        let body = integer(modulus) + integer(exponent)
        let der = Data([0x30] + length(body.count) + body)
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }
}
