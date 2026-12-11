import Foundation
import GwydionCore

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

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeoutInterval: TimeInterval = 20,
        maxResponseBytes: Int = 5 * 1024 * 1024,
        validatesStatus: Bool = true
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeoutInterval = timeoutInterval
        self.maxResponseBytes = maxResponseBytes
        self.validatesStatus = validatesStatus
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

/// Validates every redirect hop against `URLSafetyPolicy` to prevent SSRF via 30x redirects.
public final class RedirectValidatingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: URLSafetyPolicy
    private let maxRedirects: Int
    private let lock = NSLock()
    private var redirectCount = 0
    private var blockedError: GwydionError?

    public init(policy: URLSafetyPolicy, maxRedirects: Int = 5) {
        self.policy = policy
        self.maxRedirects = maxRedirects
    }

    public var capturedError: GwydionError? {
        lock.lock()
        defer { lock.unlock() }
        return blockedError
    }

    public func validateRedirectTarget(_ url: URL) -> Result<URL, GwydionError> {
        lock.lock()
        defer { lock.unlock() }
        redirectCount += 1
        if redirectCount > maxRedirects {
            let err = GwydionError.unsafeURL(String(localized: "Exceeded maximum redirect count (\(maxRedirects)).", bundle: .module))
            blockedError = err
            return .failure(err)
        }
        do {
            let safe = try URLValidator.validateFetchURL(url, policy: policy)
            return .success(safe)
        } catch let err as GwydionError {
            blockedError = err
            return .failure(err)
        } catch {
            let err = GwydionError.unsafeURL(error.localizedDescription)
            blockedError = err
            return .failure(err)
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url else {
            lock.lock()
            blockedError = .unsafeURL(String(localized: "Redirect missing destination URL.", bundle: .module))
            lock.unlock()
            completionHandler(nil)
            return
        }

        switch validateRedirectTarget(targetURL) {
        case .success:
            completionHandler(request)
        case .failure:
            task.cancel()
            completionHandler(nil)
        }
    }
}

public final class URLSessionHTTPClient: HTTPClient, Sendable {
    private let policy: URLSafetyPolicy
    private let userAgent: String
    private let maxRedirects: Int

    public init(
        policy: URLSafetyPolicy = .default,
        userAgent: String = "Gwydion/0.1",
        maxRedirects: Int = 5
    ) {
        self.policy = policy
        self.userAgent = userAgent
        self.maxRedirects = maxRedirects
    }

    public func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        let safeURL = try URLValidator.validateFetchURL(request.url, policy: policy)
        var urlRequest = URLRequest(url: safeURL, timeoutInterval: request.timeoutInterval)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.setValue("application/feed+json, application/atom+xml, application/rss+xml, application/xml;q=0.9, text/xml;q=0.8", forHTTPHeaderField: "Accept")
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = request.timeoutInterval * 2

        let delegate = RedirectValidatingDelegate(policy: policy, maxRedirects: maxRedirects)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (bytes, rawResponse) = try await session.bytes(for: urlRequest)
            if let redirectError = delegate.capturedError {
                throw redirectError
            }
            guard let httpResponse = rawResponse as? HTTPURLResponse else {
                throw GwydionError.malformed(String(localized: "Non-HTTP response received.", bundle: .module))
            }

            if httpResponse.expectedContentLength > Int64(request.maxResponseBytes) {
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

            var headers: [String: String] = [:]
            for (k, v) in httpResponse.allHeaderFields {
                headers[String(describing: k)] = String(describing: v)
            }

            let finalURL = httpResponse.url ?? safeURL
            let response = HTTPResponse(
                statusCode: httpResponse.statusCode,
                headers: headers,
                body: buffer,
                finalURL: finalURL
            )
            return request.validatesStatus ? try HTTPStatusMapper.validate(response) : response
        } catch let err as GwydionError {
            throw err
        } catch let urlError as URLError {
            if let redirectError = delegate.capturedError {
                throw redirectError
            }
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost:
                throw GwydionError.offline
            case .timedOut:
                throw GwydionError.transient(String(localized: "Request timed out.", bundle: .module))
            default:
                throw GwydionError.transient(urlError.localizedDescription)
            }
        } catch {
            if let redirectError = delegate.capturedError {
                throw redirectError
            }
            throw GwydionError.transient(error.localizedDescription)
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
