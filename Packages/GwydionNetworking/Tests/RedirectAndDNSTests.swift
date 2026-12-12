import Foundation
import Synchronization
import Testing
@testable import GwydionNetworking
import GwydionCore

// Issue #3: public names resolving to private addresses, and credential-safe manual redirects.

private struct StubResolver: HostResolver {
    let table: [String: [IPAddress]]
    func resolve(_ host: String) async throws -> [IPAddress] {
        guard let addresses = table[host] else { throw GwydionError.offline }
        return addresses
    }
}

private func v4(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> IPAddress { .v4(a << 24 | b << 16 | c << 8 | d) }

@Suite("Address classification")
struct AddressClassificationTests {
    @Test func privateAndPublicAddresses() {
        #expect(URLValidator.isPrivateAddress(v4(10, 1, 2, 3)))
        #expect(URLValidator.isPrivateAddress(v4(169, 254, 169, 254)))
        #expect(URLValidator.isPrivateAddress(v4(127, 0, 0, 1)))
        #expect(!URLValidator.isPrivateAddress(v4(93, 184, 216, 34)))
        let loopback6 = IPAddress.v6(Array(repeating: 0, count: 15) + [1])
        #expect(URLValidator.isPrivateAddress(loopback6))
        let mapped = IPAddress.v6(Array(repeating: 0, count: 10) + [0xFF, 0xFF, 192, 168, 0, 1])
        #expect(URLValidator.isPrivateAddress(mapped))
        let nat64 = IPAddress.v6([0x00, 0x64, 0xFF, 0x9B] + Array(repeating: 0, count: 8) + [10, 0, 0, 1])
        #expect(URLValidator.isPrivateAddress(nat64))
        let publicV6 = IPAddress.v6([0x26, 0x06, 0x47, 0x00] + Array(repeating: 0, count: 11) + [1])
        #expect(!URLValidator.isPrivateAddress(publicV6))
    }
}

@Suite("DNS guard")
struct AddressGuardTests {
    private let resolver = StubResolver(table: [
        "public.example": [v4(93, 184, 216, 34)],
        "rebind.example": [v4(93, 184, 216, 34), v4(10, 0, 0, 5)],
        "metadata.example": [v4(169, 254, 169, 254)],
    ])

    @Test func publicNamePasses() async throws {
        try await AddressGuard.check(URL(string: "https://public.example/feed")!, policy: .default, resolver: resolver)
    }

    @Test(arguments: ["rebind.example", "metadata.example"])
    func nameResolvingToAnyPrivateAddressIsBlocked(host: String) async {
        await #expect(throws: GwydionError.self) {
            try await AddressGuard.check(URL(string: "https://\(host)/feed")!, policy: .default, resolver: resolver)
        }
    }

    @Test func localSourceModeSkipsTheCheck() async throws {
        try await AddressGuard.check(
            URL(string: "https://metadata.example/")!,
            policy: URLSafetyPolicy(allowLocalSources: true),
            resolver: resolver
        )
    }

    @Test func systemResolverResolvesLocalhostToLoopback() async throws {
        let addresses = try await SystemHostResolver().resolve("localhost")
        #expect(!addresses.isEmpty && addresses.allSatisfy(URLValidator.isPrivateAddress))
    }
}

@Suite("Redirect planning")
struct RedirectPlannerTests {
    private func response(_ status: Int, location: String, url: String) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: ["Location": location], body: Data(), finalURL: URL(string: url)!)
    }

    @Test func crossOriginRedirectDropsCredentials() throws {
        let request = HTTPRequest(
            url: URL(string: "https://pds.example/xrpc/x")!,
            headers: ["Authorization": "DPoP secret", "DPoP": "proof", "Accept": "application/json"]
        )
        let next = try #require(RedirectPlanner.next(after: request, response: response(302, location: "https://elsewhere.example/x", url: "https://pds.example/xrpc/x")))
        #expect(next.headers["Authorization"] == nil && next.headers["DPoP"] == nil)
        #expect(next.headers["Accept"] == "application/json")
    }

    @Test func sameOriginRedirectKeepsCredentialsAndResolvesRelativeLocation() throws {
        let request = HTTPRequest(url: URL(string: "https://pds.example/a")!, headers: ["Authorization": "Bearer t"])
        let next = try #require(RedirectPlanner.next(after: request, response: response(307, location: "/b?x=1", url: "https://pds.example/a")))
        #expect(next.url.absoluteString == "https://pds.example/b?x=1")
        #expect(next.headers["Authorization"] == "Bearer t")
    }

    @Test func schemeOrPortChangeIsCrossOrigin() throws {
        let request = HTTPRequest(url: URL(string: "https://pds.example/a")!, headers: ["Authorization": "Bearer t"])
        let next = try #require(RedirectPlanner.next(after: request, response: response(301, location: "https://pds.example:8443/a", url: "https://pds.example/a")))
        #expect(next.headers["Authorization"] == nil)
    }

    @Test func methodRewriting() throws {
        let post = HTTPRequest(url: URL(string: "https://a.example/t")!, method: "POST", headers: ["Content-Type": "application/x-www-form-urlencoded"], body: Data("x=1".utf8))
        let after303 = try #require(RedirectPlanner.next(after: post, response: response(303, location: "/done", url: "https://a.example/t")))
        #expect(after303.method == "GET" && after303.body == nil && after303.headers["Content-Type"] == nil)
        let after307 = try #require(RedirectPlanner.next(after: post, response: response(307, location: "/t2", url: "https://a.example/t")))
        #expect(after307.method == "POST" && after307.body == Data("x=1".utf8))
    }

    @Test func nonRedirectsAndMissingLocationEndTheChain() {
        let request = HTTPRequest(url: URL(string: "https://a.example/")!)
        #expect(RedirectPlanner.next(after: request, response: HTTPResponse(statusCode: 200, headers: [:], body: Data(), finalURL: request.url)) == nil)
        #expect(RedirectPlanner.next(after: request, response: HTTPResponse(statusCode: 302, headers: [:], body: Data(), finalURL: request.url)) == nil)
        #expect(RedirectPlanner.next(after: request, response: HTTPResponse(statusCode: 304, headers: ["Location": "/x"], body: Data(), finalURL: request.url)) == nil)
    }
}

/// Stub transport for the real `URLSessionHTTPClient` (no network). Routes by host.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Recorded: Sendable { let url: URL; let headers: [String: String] }
    static let log = Mutex<[Recorded]>([])
    static let routes = Mutex<[String: (Int, [String: String], String)]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.log.withLock { $0.append(Recorded(url: url, headers: request.allHTTPHeaderFields ?? [:])) }
        let route = Self.routes.withLock { $0[url.host ?? ""] } ?? (404, [:], "")
        let response = HTTPURLResponse(url: url, statusCode: route.0, httpVersion: "HTTP/1.1", headerFields: route.1)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(route.2.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("URLSessionHTTPClient redirects", .serialized)
struct ClientRedirectIntegrationTests {
    private let resolver = StubResolver(table: [
        "start.example": [v4(93, 184, 216, 34)],
        "other.example": [v4(93, 184, 216, 35)],
        "internal.example": [v4(10, 0, 0, 7)],
    ])

    private func client() -> URLSessionHTTPClient {
        URLSessionHTTPClient(resolver: resolver, protocolClasses: [StubURLProtocol.self])
    }

    @Test func followsCrossOriginRedirectWithoutLeakingToken() async throws {
        StubURLProtocol.log.withLock { $0 = [] }
        StubURLProtocol.routes.withLock {
            $0 = [
                "start.example": (302, ["Location": "https://other.example/feed"], ""),
                "other.example": (200, ["Content-Type": "application/json"], "{}"),
            ]
        }
        let response = try await client().perform(
            HTTPRequest(url: URL(string: "https://start.example/feed")!, headers: ["Authorization": "Bearer secret-token"])
        )
        #expect(response.statusCode == 200)
        let log = StubURLProtocol.log.withLock { $0 }
        #expect(log.map { $0.url.host ?? "" } == ["start.example", "other.example"])
        #expect(log[0].headers["Authorization"] == "Bearer secret-token")
        #expect(log[1].headers["Authorization"] == nil)
    }

    @Test func destinationRuleRefusesRedirectTargetBeforeAnyRequest() async throws {
        StubURLProtocol.log.withLock { $0 = [] }
        StubURLProtocol.routes.withLock {
            $0 = [
                "start.example": (302, ["Location": "https://other.example/feed"], ""),
                "other.example": (200, [:], "{}"),
            ]
        }
        let guarded = URLSessionHTTPClient(
            resolver: resolver,
            protocolClasses: [StubURLProtocol.self],
            refusesDestination: { $0.host == "other.example" ? "held back" : nil }
        )
        await #expect(throws: GwydionError.unsupported("held back")) {
            _ = try await guarded.perform(HTTPRequest(url: URL(string: "https://start.example/feed")!))
        }
        // The redirect target was never contacted.
        #expect(StubURLProtocol.log.withLock { $0 }.map { $0.url.host ?? "" } == ["start.example"])

        // A refused first URL sends nothing at all.
        StubURLProtocol.log.withLock { $0 = [] }
        await #expect(throws: GwydionError.self) {
            _ = try await guarded.perform(HTTPRequest(url: URL(string: "https://other.example/feed")!))
        }
        #expect(StubURLProtocol.log.withLock { $0 }.isEmpty)
    }

    @Test func refusesRedirectToNameResolvingPrivately() async throws {
        StubURLProtocol.log.withLock { $0 = [] }
        StubURLProtocol.routes.withLock {
            $0 = ["start.example": (302, ["Location": "https://internal.example/admin"], "")]
        }
        await #expect(throws: GwydionError.self) {
            try await client().perform(HTTPRequest(url: URL(string: "https://start.example/feed")!))
        }
        #expect(StubURLProtocol.log.withLock { $0.map { $0.url.host ?? "" } } == ["start.example"], "no request may reach the private host")
    }

    @Test func refusesInitialRequestToNameResolvingPrivately() async throws {
        StubURLProtocol.log.withLock { $0 = [] }
        await #expect(throws: GwydionError.self) {
            try await client().perform(HTTPRequest(url: URL(string: "https://internal.example/feed")!))
        }
        #expect(StubURLProtocol.log.withLock { $0.isEmpty })
    }

    @Test func redirectWithLargeBodyIsFollowedWithoutReadingIt() async throws {
        StubURLProtocol.log.withLock { $0 = [] }
        let large = String(repeating: "x", count: 6 * 1024 * 1024)   // over the 5 MiB default cap
        StubURLProtocol.routes.withLock {
            $0 = [
                "start.example": (302, ["Location": "https://other.example/feed", "Content-Length": String(large.utf8.count)], large),
                "other.example": (200, ["Content-Type": "application/json"], "{}"),
            ]
        }
        let response = try await client().perform(HTTPRequest(url: URL(string: "https://start.example/feed")!))
        #expect(response.statusCode == 200 && response.body == Data("{}".utf8))
    }

    @Test func exhaustedDeadlineFailsBeforeAnyRequest() async throws {
        StubURLProtocol.log.withLock { $0 = [] }
        await #expect(throws: GwydionError.self) {
            try await client().perform(HTTPRequest(url: URL(string: "https://start.example/feed")!, timeoutInterval: 0))
        }
        #expect(StubURLProtocol.log.withLock { $0.isEmpty })
    }

    @Test func redirectLoopIsBounded() async throws {
        StubURLProtocol.routes.withLock { $0 = ["start.example": (302, ["Location": "https://start.example/again"], "")] }
        await #expect(throws: GwydionError.self) {
            try await client().perform(HTTPRequest(url: URL(string: "https://start.example/feed")!))
        }
    }
}

@Suite("Resume once")
struct ResumeOnceTests {
    @Test func firstOutcomeWinsAndLaterOnesAreIgnored() async throws {
        let gate = ResumeOnce<Int>()
        let value = try await withCheckedThrowingContinuation { continuation in
            gate.install(continuation)
            gate.resume(.success(1))
            gate.resume(.failure(CancellationError()))
            gate.resume(.success(2))
        }
        #expect(value == 1)
    }

    @Test func outcomeBeforeInstallIsDelivered() async throws {
        let gate = ResumeOnce<Int>()
        gate.resume(.success(7))
        gate.resume(.success(8))
        let value = try await withCheckedThrowingContinuation { gate.install($0) }
        #expect(value == 7)
    }

    @Test func cancelledLookupReturnsPromptly() async {
        let task = Task { try await SystemHostResolver(timeout: 30).resolve("localhost") }
        task.cancel()
        // Either the lookup already finished or cancellation released the wait; it must not hang.
        _ = await task.result
    }

    @Test func timeoutBoundsTheWait() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        _ = try? await SystemHostResolver(timeout: 0.05).resolve("localhost")
        #expect(clock.now - start < .seconds(5))
    }
}

/// Review of PR #47: only a real loss of connectivity reads as "offline"; a name that does not resolve is a wrong
/// or dead address, so one broken feed never makes the whole app say "You're offline".
@Suite("Offline versus host not found")
struct OfflineMappingTests {
    @Test("Lost connectivity maps to offline", arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed])
    func connectivityIsOffline(code: URLError.Code) {
        #expect(URLSessionHTTPClient.mapped(URLError(code), host: "example.com") == .offline)
    }

    @Test("Cannot find host maps to host not found, not offline")
    func cannotFindHost() {
        #expect(URLSessionHTTPClient.mapped(URLError(.cannotFindHost), host: "gone.example") == .hostNotFound("gone.example"))
    }

    @Test("DNS: no such name is host not found; try again is offline")
    func lookupStatuses() {
        #expect(SystemHostResolver.lookupError(status: EAI_NONAME, host: "gone.example") == .hostNotFound("gone.example"))
        #expect(SystemHostResolver.lookupError(status: EAI_AGAIN, host: "gone.example") == .offline)
        if case .transient = SystemHostResolver.lookupError(status: EAI_FAIL, host: "gone.example") {} else {
            Issue.record("A non-recoverable DNS failure should be a temporary error, not offline or not found")
        }
    }

    @Test("A name that resolves to no address is host not found")
    func emptyAnswer() async {
        await #expect(throws: GwydionError.hostNotFound("empty.example")) {
            try await AddressGuard.check(URL(string: "https://empty.example/feed")!, policy: .default, resolver: StubResolver(table: ["empty.example": []]))
        }
    }

    @Test("The system resolver reports a reserved, never-existing name as host not found")
    func systemResolverUnknownName() async {
        // RFC 6761: `.invalid` never resolves. Without a network the lookup may say "try again" instead.
        do {
            _ = try await SystemHostResolver().resolve("no-such-host.invalid")
            Issue.record("A .invalid name resolved")
        } catch let error as GwydionError {
            #expect(error == .hostNotFound("no-such-host.invalid") || error == .offline)
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test("Host not found has its own message")
    func message() {
        #expect(GwydionError.hostNotFound("gone.example").errorDescription == "This address could not be found: gone.example")
    }
}
