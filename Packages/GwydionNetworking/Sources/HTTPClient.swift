import Foundation
import GwydionCore
import Synchronization

/// Which kinds of network path a request may use. Maps to `URLRequest.allowsConstrainedNetworkAccess`
/// (Low Data Mode) and `allowsExpensiveNetworkAccess` (cellular, personal hotspot). A refusal by
/// the system surfaces as `GwydionError.networkRestricted`, not `.offline`.
public struct NetworkAccessPolicy: Sendable, Equatable, Hashable {
    public var allowsConstrainedNetworkAccess: Bool
    public var allowsExpensiveNetworkAccess: Bool

    public init(allowsConstrainedNetworkAccess: Bool = true, allowsExpensiveNetworkAccess: Bool = true) {
        self.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        self.allowsExpensiveNetworkAccess = allowsExpensiveNetworkAccess
    }

    /// Any path (feeds, sign-in): the user asked for this content.
    public static let unrestricted = NetworkAccessPolicy()
    /// Optional media: stays off constrained (Low Data Mode) paths, allowed on cellular.
    public static let respectsLowDataMode = NetworkAccessPolicy(allowsConstrainedNetworkAccess: false)
}

public struct HTTPRequest: Sendable, Equatable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data?
    public let timeoutInterval: TimeInterval
    public let maxResponseBytes: Int
    /// When false, non-2xx responses are returned (not thrown) so protocols that carry state in error
    /// responses (e.g. DPoP nonces on 400/401) can read headers and bodies.
    public let validatesStatus: Bool
    public let networkAccess: NetworkAccessPolicy
    /// When set (lower-case, e.g. `"image/"`), a final 2xx response whose `Content-Type` does not
    /// start with it fails with `GwydionError.unsupported` before its body is read.
    public let requiredContentTypePrefix: String?

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeoutInterval: TimeInterval = 20,
        maxResponseBytes: Int = 5 * 1024 * 1024,
        validatesStatus: Bool = true,
        networkAccess: NetworkAccessPolicy = .unrestricted,
        requiredContentTypePrefix: String? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeoutInterval = timeoutInterval
        self.maxResponseBytes = maxResponseBytes
        self.validatesStatus = validatesStatus
        self.networkAccess = networkAccess
        self.requiredContentTypePrefix = requiredContentTypePrefix?.lowercased()
    }

    /// A copy aimed at another URL (redirect hops), keeping every other setting.
    func with(url: URL) -> HTTPRequest {
        HTTPRequest(
            url: url,
            method: method,
            headers: headers,
            body: body,
            timeoutInterval: timeoutInterval,
            maxResponseBytes: maxResponseBytes,
            validatesStatus: validatesStatus,
            networkAccess: networkAccess,
            requiredContentTypePrefix: requiredContentTypePrefix
        )
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data
    public let finalURL: URL

    public init(statusCode: Int, headers: [String: String], body: Data, finalURL: URL) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.finalURL = finalURL
    }

    public func headerValue(for name: String) -> String? {
        let lower = name.lowercased()
        for (k, v) in headers where k.lowercased() == lower {
            return v
        }
        return nil
    }
}

public protocol HTTPClient: Sendable {
    func perform(_ request: HTTPRequest) async throws -> HTTPResponse
}

public enum RetryAfterParser {
    public static func parse(_ rawValue: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds >= 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return max(0, date.timeIntervalSince(now))
            }
        }
        return nil
    }
}

public enum HTTPStatusMapper {
    public static func validate(_ response: HTTPResponse, now: Date = Date()) throws -> HTTPResponse {
        switch response.statusCode {
        case 200...299, 304:
            return response
        case 401:
            throw GwydionError.unauthorized
        case 403:
            throw GwydionError.forbidden
        case 404, 410:
            throw GwydionError.notFound(String(localized: "HTTP \(response.statusCode) for \(response.finalURL.absoluteString)", bundle: .module))
        case 429:
            let retryAfter = RetryAfterParser.parse(response.headerValue(for: "Retry-After"), now: now)
            throw GwydionError.rateLimited(retryAfter: retryAfter)
        case 500...599:
            throw GwydionError.transient(String(localized: "Server error HTTP \(response.statusCode)", bundle: .module))
        default:
            throw GwydionError.transient(String(localized: "Unexpected HTTP status \(response.statusCode)", bundle: .module))
        }
    }
}

/// Counts and validates redirect hops against `URLSafetyPolicy` to prevent SSRF via 30x redirects.
public final class RedirectValidatingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private struct State {
        var redirectCount = 0
        var blockedError: GwydionError?
    }

    private let policy: URLSafetyPolicy
    private let maxRedirects: Int
    private let state = Mutex(State())

    public init(policy: URLSafetyPolicy, maxRedirects: Int = 5) {
        self.policy = policy
        self.maxRedirects = maxRedirects
    }

    public var capturedError: GwydionError? {
        state.withLock { $0.blockedError }
    }

    public func validateRedirectTarget(_ url: URL) -> Result<URL, GwydionError> {
        state.withLock { state in
            state.redirectCount += 1
            if state.redirectCount > maxRedirects {
                let err = GwydionError.unsafeURL(String(localized: "Exceeded maximum redirect count (\(maxRedirects)).", bundle: .module))
                state.blockedError = err
                return .failure(err)
            }
            do {
                let safe = try URLValidator.validateFetchURL(url, policy: policy)
                return .success(safe)
            } catch let err as GwydionError {
                state.blockedError = err
                return .failure(err)
            } catch {
                let err = GwydionError.unsafeURL(error.localizedDescription)
                state.blockedError = err
                return .failure(err)
            }
        }
    }

    /// Redirects are never followed automatically: `URLSessionHTTPClient` follows them itself so it
    /// can validate and resolve each hop and drop credentials on cross-origin hops.
    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public final class URLSessionHTTPClient: HTTPClient, @unchecked Sendable {  // immutable; AnyClass is not Sendable
    private let policy: URLSafetyPolicy
    private let userAgent: String
    private let maxRedirects: Int
    private let resolver: any HostResolver
    /// Test seam only: extra `URLProtocol` classes for the ephemeral session (stub transports).
    private let protocolClasses: [AnyClass]
    /// Caller-owned destination rule, checked before the first request and before every redirect hop. It
    /// returns a refusal reason for URLs the app must never contact (e.g. platforms the user switched off),
    /// so a redirect cannot reach them either. `nil` allows the URL.
    private let refusesDestination: (@Sendable (URL) -> String?)?

    public init(
        policy: URLSafetyPolicy = .default,
        userAgent: String = GwydionUserAgent.value,
        maxRedirects: Int = 5,
        resolver: any HostResolver = SystemHostResolver(),
        protocolClasses: [AnyClass] = [],
        refusesDestination: (@Sendable (URL) -> String?)? = nil
    ) {
        self.policy = policy
        self.userAgent = userAgent
        self.maxRedirects = maxRedirects
        self.resolver = resolver
        self.protocolClasses = protocolClasses
        self.refusesDestination = refusesDestination
    }

    public func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        let hops = RedirectValidatingDelegate(policy: policy, maxRedirects: maxRedirects)
        // One deadline for the whole chain, DNS checks included, so redirects cannot extend it.
        let deadline = Date().addingTimeInterval(request.timeoutInterval * 2)
        var current = request
        var url = try URLValidator.validateFetchURL(request.url, policy: policy)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw GwydionError.transient(String(localized: "Request timed out.", bundle: .module)) }
            if let reason = refusesDestination?(url) { throw GwydionError.unsupported(reason) }
            try await AddressGuard.check(url, policy: policy, resolver: resolver)
            let response = try await performSingle(current, url: url, delegate: hops, remaining: deadline.timeIntervalSinceNow)
            if let next = RedirectPlanner.next(after: current.with(url: url), response: response) {
                switch hops.validateRedirectTarget(next.url) {
                case let .failure(error): throw error
                case let .success(safe):
                    current = next
                    url = safe
                    continue
                }
            }
            return request.validatesStatus ? try HTTPStatusMapper.validate(response) : response
        }
    }

    private func performSingle(
        _ request: HTTPRequest,
        url: URL,
        delegate: RedirectValidatingDelegate,
        remaining: TimeInterval
    ) async throws -> HTTPResponse {
        guard remaining > 0 else { throw GwydionError.transient(String(localized: "Request timed out.", bundle: .module)) }
        let hopTimeout = min(request.timeoutInterval, remaining)
        var urlRequest = URLRequest(url: url, timeoutInterval: hopTimeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.setValue("application/feed+json, application/atom+xml, application/rss+xml, application/xml;q=0.9, text/xml;q=0.8", forHTTPHeaderField: "Accept")
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        urlRequest.allowsConstrainedNetworkAccess = request.networkAccess.allowsConstrainedNetworkAccess
        urlRequest.allowsExpensiveNetworkAccess = request.networkAccess.allowsExpensiveNetworkAccess

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = hopTimeout
        configuration.timeoutIntervalForResource = remaining
        configuration.allowsConstrainedNetworkAccess = request.networkAccess.allowsConstrainedNetworkAccess
        configuration.allowsExpensiveNetworkAccess = request.networkAccess.allowsExpensiveNetworkAccess
        if !protocolClasses.isEmpty {
            configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        }

        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (bytes, rawResponse) = try await session.bytes(for: urlRequest)
            guard let httpResponse = rawResponse as? HTTPURLResponse else {
                throw GwydionError.malformed(String(localized: "Non-HTTP response received.", bundle: .module))
            }
            var headers: [String: String] = [:]
            for (k, v) in httpResponse.allHeaderFields {
                headers[String(describing: k)] = String(describing: v)
            }
            // A redirect's own body is never needed: return its headers without reading (or
            // size-checking) the body, and cancel the transfer.
            if RedirectPlanner.isRedirect(httpResponse.statusCode), httpResponse.value(forHTTPHeaderField: "Location") != nil {
                bytes.task.cancel()
                return HTTPResponse(statusCode: httpResponse.statusCode, headers: headers, body: Data(), finalURL: httpResponse.url ?? url)
            }
            if let prefix = request.requiredContentTypePrefix, (200...299).contains(httpResponse.statusCode) {
                let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "")
                    .trimmingCharacters(in: .whitespaces).lowercased()
                guard contentType.hasPrefix(prefix) else {
                    bytes.task.cancel()
                    throw GwydionError.unsupported(String(localized: "Unexpected content type '\(contentType)'.", bundle: .module))
                }
            }
            if httpResponse.expectedContentLength > Int64(request.maxResponseBytes) {
                bytes.task.cancel()
                throw GwydionError.responseTooLarge(request.maxResponseBytes)
            }
            var buffer = Data()
            if httpResponse.expectedContentLength > 0 {
                buffer.reserveCapacity(min(Int(httpResponse.expectedContentLength), request.maxResponseBytes))
            }
            for try await byte in bytes {
                if buffer.count >= request.maxResponseBytes {
                    throw GwydionError.responseTooLarge(request.maxResponseBytes)
                }
                buffer.append(byte)
            }
            return HTTPResponse(
                statusCode: httpResponse.statusCode,
                headers: headers,
                body: buffer,
                finalURL: httpResponse.url ?? url
            )
        } catch let err as GwydionError {
            throw err
        } catch let urlError as URLError {
            throw Self.mapped(urlError, host: url.host ?? url.absoluteString)
        } catch {
            throw GwydionError.transient(error.localizedDescription)
        }
    }

    /// Only a real loss of connectivity is `.offline`; a name that does not resolve is a wrong or dead address
    /// (`.hostNotFound`), so one broken feed never makes the app say "You're offline".
    static func mapped(_ urlError: URLError, host: String) -> GwydionError {
        if let reason = urlError.networkUnavailableReason, reason == .constrained || reason == .expensive {
            return .networkRestricted
        }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return .offline
        case .cannotFindHost:
            return .hostNotFound(host)
        case .timedOut:
            return .transient(String(localized: "Request timed out.", bundle: .module))
        default:
            return .transient(urlError.localizedDescription)
        }
    }
}

extension HTTPRequest {
    /// `application/x-www-form-urlencoded` body per the WHATWG URL standard (space as `+`).
    public static func formEncoded(_ fields: [(String, String)]) -> Data {
        // ASCII only: `CharacterSet.alphanumerics` would leave non-ASCII letters unencoded.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*")
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? ""
        }
        return Data(fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&").utf8)
    }
}
