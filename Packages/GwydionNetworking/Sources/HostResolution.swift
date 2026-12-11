import Foundation
import GwydionCore
#if canImport(Darwin)
import Darwin
#endif

/// Resolves host names to addresses so fetches can refuse public names that point at private
/// networks (issue #3). Injectable for tests.
public protocol HostResolver: Sendable {
    func resolve(_ host: String) async throws -> [IPAddress]
}

/// `getaddrinfo` on a background queue (it blocks), never on the cooperative pool or main actor.
public struct SystemHostResolver: HostResolver {
    public init() {}

    public func resolve(_ host: String) async throws -> [IPAddress] {
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                var result: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(name, nil, &hints, &result)
                guard status == 0, let first = result else {
                    continuation.resume(throwing: GwydionError.offline)
                    return
                }
                defer { freeaddrinfo(first) }
                var addresses: [IPAddress] = []
                var cursor: UnsafeMutablePointer<addrinfo>? = first
                while let info = cursor {
                    if info.pointee.ai_family == AF_INET, let raw = info.pointee.ai_addr {
                        let v4 = raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                        addresses.append(.v4(UInt32(bigEndian: v4)))
                    } else if info.pointee.ai_family == AF_INET6, let raw = info.pointee.ai_addr {
                        let bytes = raw.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                            withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) }
                        }
                        addresses.append(.v6(bytes))
                    }
                    cursor = info.pointee.ai_next
                }
                continuation.resume(returning: addresses)
            }
        }
    }
}

public enum AddressGuard {
    /// Throws unless every address the host resolves to is public. Literal addresses and local
    /// names were already rejected by `URLValidator`; this catches public names that resolve to
    /// private, loopback or link-local addresses (DNS rebinding, internal split-horizon names).
    ///
    /// Residual risk (documented in ADR-0001): URLSession resolves again when it connects, so an
    /// attacker-controlled DNS server could still race this check with a very short TTL.
    public static func check(_ url: URL, policy: URLSafetyPolicy, resolver: any HostResolver) async throws {
        guard !policy.allowLocalSources, let host = url.host, !host.isEmpty else { return }
        let addresses = try await resolver.resolve(host)
        guard !addresses.isEmpty else { throw GwydionError.offline }
        if addresses.contains(where: URLValidator.isPrivateAddress) {
            throw GwydionError.unsafeURL("'\(host)' resolves to a private or local network address.")
        }
    }
}

/// Manual redirect handling (RFC 9110 §15.4), so every hop is validated and credentials never
/// follow a redirect to another origin.
public enum RedirectPlanner {
    static let credentialHeaders: Set<String> = ["authorization", "cookie", "dpop", "proxy-authorization"]

    public static func isRedirect(_ status: Int) -> Bool {
        [301, 302, 303, 307, 308].contains(status)
    }

    /// The request to send next, or `nil` when the response carries no usable `Location`.
    public static func next(after request: HTTPRequest, response: HTTPResponse) -> HTTPRequest? {
        guard isRedirect(response.statusCode),
              let location = response.headerValue(for: "Location"),
              let target = URL(string: location, relativeTo: request.url)?.absoluteURL
        else { return nil }

        var method = request.method
        var body = request.body
        var headers = request.headers
        // 303 always becomes GET; 301/302 turn POST into GET (what every client does in practice).
        if response.statusCode == 303 || ([301, 302].contains(response.statusCode) && method == "POST") {
            method = "GET"
            body = nil
            headers = headers.filter { $0.key.lowercased() != "content-type" }
        }
        if origin(of: target) != origin(of: request.url) {
            headers = headers.filter { !credentialHeaders.contains($0.key.lowercased()) }
        }
        return HTTPRequest(
            url: target,
            method: method,
            headers: headers,
            body: body,
            timeoutInterval: request.timeoutInterval,
            maxResponseBytes: request.maxResponseBytes,
            validatesStatus: request.validatesStatus
        )
    }

    static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
        return "\(scheme)://\(url.host?.lowercased() ?? ""):\(port)"
    }
}
