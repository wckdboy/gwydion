import Foundation
import GwydionCore
import Synchronization
#if canImport(Darwin)
import Darwin
#endif

/// Resolves host names to addresses so fetches can refuse public names that point at private
/// networks (issue #3). Injectable for tests.
public protocol HostResolver: Sendable {
    func resolve(_ host: String) async throws -> [IPAddress]
}

/// `getaddrinfo` on a background queue (it blocks), never on the cooperative pool or main actor.
/// The wait is bounded by `timeout` and released immediately on task cancellation; a lookup that
/// finishes after that still frees its results and its outcome is discarded.
public struct SystemHostResolver: HostResolver {
    public let timeout: TimeInterval

    public init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    public func resolve(_ host: String) async throws -> [IPAddress] {
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let gate = ResumeOnce<[IPAddress]>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                    gate.resume(.failure(GwydionError.transient(String(localized: "Looking up \(name) timed out.", bundle: .module))))
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    gate.resume(Result { try Self.lookup(name) })
                }
            }
        } onCancel: {
            gate.resume(.failure(CancellationError()))
        }
    }

    /// What a failed `getaddrinfo` means for the user. Only "try again" (`EAI_AGAIN`: no DNS server could be
    /// reached) is a lost connection; "no such name" is a wrong or dead address, not "offline". Anything else is a
    /// temporary failure described by the system.
    static func lookupError(status: Int32, host: String) -> GwydionError {
        switch status {
        case EAI_AGAIN:
            return .offline
        case EAI_NONAME, EAI_NODATA, 0:
            // 0 with no results: the name exists but has no usable address, which reads the same to the user.
            return .hostNotFound(host)
        default:
            return .transient(String(cString: gai_strerror(status)))
        }
    }

    private static func lookup(_ name: String) throws -> [IPAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(name, nil, &hints, &result)
        guard status == 0, let first = result else {
            throw lookupError(status: status, host: name)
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
        return addresses
    }
}

/// Resumes a continuation at most once, whichever of completion, deadline or cancellation comes
/// first. A resume that arrives before the continuation is installed is kept and delivered then.
final class ResumeOnce<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, Error>?
        var pending: Result<Value, Error>?
        var finished = false
    }

    private let state = Mutex(State())

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        let early: Result<Value, Error>? = state.withLock { state in
            if let pending = state.pending {
                state.finished = true
                return pending
            }
            state.continuation = continuation
            return nil
        }
        // Resumed outside the lock, like `resume`.
        if let early { continuation.resume(with: early) }
    }

    func resume(_ result: Result<Value, Error>) {
        let waiting: CheckedContinuation<Value, Error>? = state.withLock { state in
            guard !state.finished else { return nil }
            guard let continuation = state.continuation else {
                state.pending = state.pending ?? result
                return nil
            }
            state.finished = true
            state.continuation = nil
            return continuation
        }
        waiting?.resume(with: result)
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
        guard !addresses.isEmpty else { throw GwydionError.hostNotFound(host) }
        if addresses.contains(where: URLValidator.isPrivateAddress) {
            throw GwydionError.unsafeURL(String(localized: "'\(host)' resolves to a private or local network address.", bundle: .module))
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
            validatesStatus: request.validatesStatus,
            networkAccess: request.networkAccess,
            requiredContentTypePrefix: request.requiredContentTypePrefix
        )
    }

    static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
        return "\(scheme)://\(url.host?.lowercased() ?? ""):\(port)"
    }
}
