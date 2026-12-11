import CryptoKit
import Foundation
import GwydionCore
import Security

/// Shared OAuth 2.0 helpers for native public-client flows (ADR-0002).
public enum OAuthSupport {
    /// Custom URL scheme for every provider callback: reverse of the owner's `gwydion.app` domain.
    public static let callbackScheme = "app.gwydion"

    /// Cryptographically random, URL-safe string (base64url, no padding).
    public static func randomToken(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return base64URL(Data(bytes))
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Validates an authorization callback and returns the code. Rejects a mismatched `state`
    /// (CSRF / mix-up), provider errors, and callbacks to an unexpected scheme or path.
    public static func authorizationCode(
        from callback: URL,
        expectedState: String,
        expectedPath: String
    ) throws -> String {
        guard callback.scheme?.lowercased() == callbackScheme,
              let components = URLComponents(url: callback, resolvingAgainstBaseURL: false)
        else { throw GwydionError.malformed(String(localized: "Unexpected sign-in callback.", bundle: .module)) }
        let path = (components.host.map { "/" + $0 } ?? "") + components.path
        guard path == expectedPath else { throw GwydionError.malformed(String(localized: "Unexpected sign-in callback path.", bundle: .module)) }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            if error == "access_denied" { throw GwydionError.unauthorized }
            throw GwydionError.malformed(String(localized: "Sign-in failed: \(error)", bundle: .module))
        }
        guard let state = value("state"), state == expectedState else {
            throw GwydionError.malformed(String(localized: "Sign-in state did not match; the request was discarded.", bundle: .module))
        }
        guard let code = value("code"), !code.isEmpty else {
            throw GwydionError.malformed(String(localized: "Sign-in returned no authorization code.", bundle: .module))
        }
        return code
    }
}

/// RFC 7636 PKCE pair (S256 only; `plain` is never used).
public struct PKCEPair: Sendable, Equatable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = OAuthSupport.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func generate() -> PKCEPair {
        PKCEPair(verifier: OAuthSupport.randomToken(byteCount: 48))
    }
}
