import CryptoKit
import Foundation
import GwydionCore

/// RFC 9449 DPoP proof signer with a per-session ES256 key (ADR-0002). The private key is persisted
/// only inside the account's credential in the `CredentialStore`.
public struct DPoPSigner: Sendable {
    private let p256: P256.Signing.PrivateKey

    public init(rawKey: Data) throws {
        p256 = try P256.Signing.PrivateKey(rawRepresentation: rawKey)
    }

    public static func generate() -> (signer: DPoPSigner, rawKey: Data) {
        let key = P256.Signing.PrivateKey()
        // A key's own raw representation always round-trips, so this cannot throw.
        return (try! DPoPSigner(rawKey: key.rawRepresentation), key.rawRepresentation)
    }

    /// Public JWK (RFC 7517) for the proof header.
    var jwk: [String: String] {
        let raw = p256.publicKey.rawRepresentation   // x || y, 32 bytes each
        return [
            "kty": "EC",
            "crv": "P-256",
            "x": OAuthSupport.base64URL(raw.prefix(32)),
            "y": OAuthSupport.base64URL(raw.suffix(32)),
        ]
    }

    /// Builds a compact JWS DPoP proof. `htu` excludes query and fragment per RFC 9449 §4.2.
    public func proof(method: String, url: URL, nonce: String?, accessToken: String?, now: Date = Date()) throws -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        guard let htu = components?.url?.absoluteString else { throw GwydionError.malformed(String(localized: "Invalid DPoP target URL.", bundle: .module)) }

        var payload: [String: Any] = [
            "jti": OAuthSupport.randomToken(byteCount: 16),
            "htm": method.uppercased(),
            "htu": htu,
            "iat": Int(now.timeIntervalSince1970),
        ]
        if let nonce { payload["nonce"] = nonce }
        if let accessToken {
            payload["ath"] = OAuthSupport.base64URL(Data(SHA256.hash(data: Data(accessToken.utf8))))
        }
        let header: [String: Any] = ["typ": "dpop+jwt", "alg": "ES256", "jwk": jwk]
        let encodedHeader = OAuthSupport.base64URL(try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]))
        let encodedPayload = OAuthSupport.base64URL(try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        let signingInput = Data("\(encodedHeader).\(encodedPayload)".utf8)
        // CryptoKit's raw ECDSA signature is r || s (64 bytes), exactly the JWS ES256 format.
        let signature = try p256.signature(for: signingInput).rawRepresentation
        return "\(encodedHeader).\(encodedPayload).\(OAuthSupport.base64URL(signature))"
    }
}

/// Server-issued DPoP nonces, tracked per origin (atproto OAuth: nonces rotate, max 5 minutes).
public actor DPoPNonceCache {
    private var nonces: [String: String] = [:]

    public init() {}

    public func nonce(for url: URL) -> String? {
        nonces[Self.origin(url)]
    }

    public func update(from headers: [String: String], for url: URL) {
        if let value = headers.first(where: { $0.key.lowercased() == "dpop-nonce" })?.value, !value.isEmpty {
            nonces[Self.origin(url)] = value
        }
    }

    static func origin(_ url: URL) -> String {
        "\(url.scheme ?? "https")://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")"
    }
}
