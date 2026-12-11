import Foundation
import Testing
import GwydionCore
@testable import GwydionNetworking

private let feedURL = URL(string: "https://example.com/feed.xml")!

private func response(_ status: Int, headers: [String: String] = [:]) -> HTTPResponse {
    HTTPResponse(statusCode: status, headers: headers, body: Data("body".utf8), finalURL: feedURL)
}

/// 2026-10-21T07:28:00Z
private let httpDateReference = Date(timeIntervalSince1970: 1_792_567_680)

@Suite("HTTPStatusMapper")
struct HTTPStatusMapperTests {
    @Test("2xx and 304 responses pass through unchanged", arguments: [200, 201, 203, 204, 206, 299, 304])
    func passes(_ status: Int) throws {
        let input = response(status)
        #expect(try HTTPStatusMapper.validate(input) == input)
    }

    @Test("401 maps to unauthorized")
    func unauthorized() {
        #expect(throws: GwydionError.unauthorized) { try HTTPStatusMapper.validate(response(401)) }
    }

    @Test("403 maps to forbidden")
    func forbidden() {
        #expect(throws: GwydionError.forbidden) { try HTTPStatusMapper.validate(response(403)) }
    }

    @Test("404 and 410 map to notFound", arguments: [404, 410])
    func notFound(_ status: Int) {
        let error = #expect(throws: GwydionError.self) { try HTTPStatusMapper.validate(response(status)) }
        guard case let .notFound(detail)? = error else {
            Issue.record("Expected notFound, got \(String(describing: error))")
            return
        }
        #expect(detail.contains("\(status)"))
    }

    @Test("429 with delta-seconds Retry-After maps to rateLimited(seconds)")
    func rateLimitedSeconds() {
        #expect(throws: GwydionError.rateLimited(retryAfter: 120)) {
            try HTTPStatusMapper.validate(response(429, headers: ["Retry-After": "120"]))
        }
    }

    @Test("Retry-After header lookup is case-insensitive")
    func rateLimitedCaseInsensitive() {
        #expect(throws: GwydionError.rateLimited(retryAfter: 30)) {
            try HTTPStatusMapper.validate(response(429, headers: ["retry-after": " 30 "]))
        }
    }

    @Test("429 with HTTP-date Retry-After maps to seconds from now")
    func rateLimitedHTTPDate() {
        let now = httpDateReference.addingTimeInterval(-90)
        #expect(throws: GwydionError.rateLimited(retryAfter: 90)) {
            try HTTPStatusMapper.validate(
                response(429, headers: ["Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"]),
                now: now
            )
        }
    }

    @Test("429 without (or with garbage) Retry-After maps to rateLimited(nil)", arguments: [nil, "soon"] as [String?])
    func rateLimitedWithoutHeader(_ header: String?) {
        let headers = header.map { ["Retry-After": $0] } ?? [:]
        #expect(throws: GwydionError.rateLimited(retryAfter: nil)) {
            try HTTPStatusMapper.validate(response(429, headers: headers))
        }
    }

    @Test("5xx maps to transient", arguments: [500, 502, 503, 504, 599])
    func serverErrors(_ status: Int) {
        let error = #expect(throws: GwydionError.self) { try HTTPStatusMapper.validate(response(status)) }
        guard case let .transient(detail)? = error else {
            Issue.record("Expected transient, got \(String(describing: error))")
            return
        }
        #expect(detail.contains("\(status)"))
    }

    @Test("Unexpected statuses (3xx other than 304, other 4xx) are transient failures", arguments: [301, 302, 400, 418, 451])
    func unexpected(_ status: Int) {
        let error = #expect(throws: GwydionError.self) { try HTTPStatusMapper.validate(response(status)) }
        guard case .transient? = error else {
            Issue.record("Expected transient, got \(String(describing: error))")
            return
        }
    }
}

@Suite("RetryAfterParser")
struct RetryAfterParserTests {
    @Test("Missing or blank values yield nil", arguments: [nil, "", "   ", "\n"] as [String?])
    func blank(_ raw: String?) {
        #expect(RetryAfterParser.parse(raw) == nil)
    }

    @Test("Delta seconds are parsed", arguments: [("0", 0.0), ("1", 1.0), ("120", 120.0), (" 3600 ", 3600.0)])
    func deltaSeconds(_ raw: String, _ expected: TimeInterval) {
        #expect(RetryAfterParser.parse(raw) == expected)
    }

    @Test("Negative or non-numeric garbage yields nil", arguments: ["-5", "abc", "12abc", "Wed, 99 Foo 2026"])
    func garbage(_ raw: String) {
        #expect(RetryAfterParser.parse(raw) == nil)
    }

    @Test("IMF-fixdate, RFC 850 and asctime HTTP-dates are parsed relative to now", arguments: [
        "Wed, 21 Oct 2026 07:28:00 GMT",
        "Wednesday, 21-Oct-26 07:28:00 GMT",
        "Wed Oct 21 07:28:00 2026",
    ])
    func httpDates(_ raw: String) {
        let now = httpDateReference.addingTimeInterval(-45)
        #expect(RetryAfterParser.parse(raw, now: now) == 45)
    }

    @Test("HTTP-dates in the past clamp to zero")
    func pastDate() {
        let now = httpDateReference.addingTimeInterval(3600)
        #expect(RetryAfterParser.parse("Wed, 21 Oct 2026 07:28:00 GMT", now: now) == 0)
    }
}

@Suite("RedirectValidatingDelegate")
struct RedirectValidatingDelegateTests {
    private func url(_ raw: String) throws -> URL { try #require(URL(string: raw)) }

    @Test("Public HTTPS redirect targets are allowed")
    func allowsPublic() throws {
        let delegate = RedirectValidatingDelegate(policy: .default)
        let result = delegate.validateRedirectTarget(try url("https://cdn.example.com/feed.xml"))
        #expect((try? result.get())?.host == "cdn.example.com")
        #expect(delegate.capturedError == nil)
    }

    @Test("Redirects to private hosts are blocked and captured", arguments: [
        "https://127.0.0.1/admin",
        "https://169.254.169.254/latest/meta-data/",
        "https://10.0.0.5/feed",
        "https://[::1]/feed",
        "https://router.local/feed",
    ])
    func blocksPrivate(_ raw: String) throws {
        let delegate = RedirectValidatingDelegate(policy: .default)
        let result = delegate.validateRedirectTarget(try url(raw))
        guard case let .failure(error) = result, case .unsafeURL = error else {
            Issue.record("Expected unsafeURL failure for \(raw), got \(result)")
            return
        }
        #expect(delegate.capturedError == error)
    }

    @Test("Downgrade to http is blocked unless the policy allows it")
    func blocksHTTPDowngrade() throws {
        let strict = RedirectValidatingDelegate(policy: .default)
        guard case .failure = strict.validateRedirectTarget(try url("http://example.com/feed.xml")) else {
            Issue.record("http redirect should be blocked by default")
            return
        }
        #expect(strict.capturedError != nil)

        let lenient = RedirectValidatingDelegate(policy: URLSafetyPolicy(allowLocalSources: false, allowInsecureHTTP: true))
        guard case .success = lenient.validateRedirectTarget(try url("http://example.com/feed.xml")) else {
            Issue.record("http redirect should be allowed when policy opts in")
            return
        }
        #expect(lenient.capturedError == nil)
    }

    @Test("Non-web schemes are blocked", arguments: ["file:///etc/passwd", "ftp://example.com/x"])
    func blocksSchemes(_ raw: String) throws {
        let delegate = RedirectValidatingDelegate(policy: URLSafetyPolicy(allowLocalSources: true, allowInsecureHTTP: true))
        guard case .failure = delegate.validateRedirectTarget(try url(raw)) else {
            Issue.record("\(raw) should be blocked")
            return
        }
    }

    @Test("Exceeding the maximum redirect count fails even for safe targets")
    func maxRedirects() throws {
        let delegate = RedirectValidatingDelegate(policy: .default, maxRedirects: 2)
        let target = try url("https://example.com/next")
        guard case .success = delegate.validateRedirectTarget(target),
              case .success = delegate.validateRedirectTarget(target)
        else {
            Issue.record("First two hops should succeed")
            return
        }
        let third = delegate.validateRedirectTarget(target)
        guard case let .failure(error) = third, case let .unsafeURL(detail) = error else {
            Issue.record("Third hop should fail with unsafeURL, got \(third)")
            return
        }
        #expect(detail.contains("redirect"))
        #expect(delegate.capturedError == error)
    }

    @Test("Local-source mode lets private redirect targets through")
    func localSourceMode() throws {
        let delegate = RedirectValidatingDelegate(policy: URLSafetyPolicy(allowLocalSources: true, allowInsecureHTTP: true))
        guard case .success = delegate.validateRedirectTarget(try url("http://192.168.1.2:8080/feed")) else {
            Issue.record("Private target should be allowed in local-source mode")
            return
        }
    }
}

@Suite("HTTP primitives")
struct HTTPPrimitiveTests {
    @Test("HTTPResponse header lookup is case-insensitive")
    func headerLookup() {
        let r = response(200, headers: ["ETag": "\"abc\"", "last-modified": "Tue, 10 Nov 2026 09:30:00 GMT"])
        #expect(r.headerValue(for: "etag") == "\"abc\"")
        #expect(r.headerValue(for: "ETAG") == "\"abc\"")
        #expect(r.headerValue(for: "Last-Modified") == "Tue, 10 Nov 2026 09:30:00 GMT")
        #expect(r.headerValue(for: "X-Missing") == nil)
    }

    @Test("HTTPRequest defaults are a bounded GET")
    func requestDefaults() {
        let request = HTTPRequest(url: feedURL)
        #expect(request.method == "GET")
        #expect(request.headers.isEmpty)
        #expect(request.maxResponseBytes == 5 * 1024 * 1024)
        #expect(request.timeoutInterval == 20)
    }

    @Test("URLSessionHTTPClient refuses unsafe URLs before any network I/O", arguments: [
        "https://127.0.0.1/feed",
        "https://169.254.169.254/latest/meta-data/",
        "http://example.com/feed",
        "file:///etc/passwd",
        "https://user:pass@example.com/feed",
    ])
    func clientRejectsUnsafeURLs(_ raw: String) async throws {
        let client = URLSessionHTTPClient()
        let url = try #require(URL(string: raw))
        let error = await #expect(throws: GwydionError.self) {
            _ = try await client.perform(HTTPRequest(url: url))
        }
        guard case .unsafeURL? = error else {
            Issue.record("Expected unsafeURL, got \(String(describing: error))")
            return
        }
    }
}
