import Foundation
import Synchronization
import Testing
import GwydionCore
import GwydionNetworking
@testable import GwydionConnectors

// Issue #18: resolution with stubbed HTTP, NodeInfo detection and Mastodon-compatible sign-in.
// Synthetic fixtures only; nothing touches the network.

private let atomFeed = """
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom"><title>Example channel</title><id>urn:x</id><updated>2026-12-01T00:00:00Z</updated>
<entry><id>urn:1</id><title>One</title><updated>2026-12-01T00:00:00Z</updated><link href="https://example.com/1"/></entry></feed>
"""

private let rssFeed = """
<?xml version="1.0"?><rss version="2.0"><channel><title>Example community</title><link>https://lemmy.example/c/swift</link>
<item><title>One</title><link>https://lemmy.example/post/1</link><guid>1</guid></item></channel></rss>
"""

private func page(_ links: String) -> String {
    "<!doctype html><html><head><title>Page</title>\(links)</head><body>Hello</body></html>"
}

/// Routes by `host + path` (query ignored) and applies the same status mapping as the real client.
private func router(_ routes: [String: (Int, String)]) -> StubHTTPClient {
    StubHTTPClient { request in
        let key = (request.url.host ?? "") + request.url.path
        let (status, body) = routes[key] ?? (404, "")
        let response = HTTPResponse(statusCode: status, headers: [:], body: Data(body.utf8), finalURL: request.url)
        return request.validatesStatus ? try HTTPStatusMapper.validate(response) : response
    }
}

@Suite("Provider resolution")
struct ProviderResolutionTests {
    @Test func documentedFeedNeedsNoFetch() async throws {
        let http = router([:])
        let feeds = try await FeedResolver(http: http).resolve("https://medium.com/@example")
        #expect(feeds == [DiscoveredFeed(url: URL(string: "https://medium.com/feed/@example")!, title: nil, provider: .rss)])
        #expect(feeds.first?.platform == .medium)
        #expect(http.requests.isEmpty)
    }

    @Test func youtubeHandleIsResolvedFromThePageAndRewritten() async throws {
        let http = router([
            "www.youtube.com/@example": (200, page(#"<link rel="alternate" type="application/rss+xml" title="RSS" href="https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv">"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("https://m.youtube.com/@example")
        #expect(feeds.map(\.url) == [URL(string: "https://www.youtube.com/xml/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv")!])
        #expect(feeds.first?.platform == .youtube)
        #expect(http.requests.count == 1)
        #expect(http.requests.first?.headers["Accept"]?.hasPrefix("text/html") == true)
    }

    @Test func githubRepositoryOffersReleasesAndTags() async throws {
        let http = router([
            "github.com/example/project/releases": (200, page("""
            <link rel="alternate" type="application/atom+xml" title="project Release Notes" href="https://github.com/example/project/releases.atom" />
            <link rel="alternate" type="application/atom+xml" title="project Tags" href="https://github.com/example/project/tags.atom" />
            """)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("github.com/example/project")
        #expect(feeds.map(\.title) == ["project Release Notes", "project Tags"])
        #expect(feeds.allSatisfy { $0.provider == .atom && $0.platform == .github })
    }

    @Test func lemmyProbeAcceptsOnlyAParsedFeed() async throws {
        let http = router(["lemmy.example/feeds/c/swift.xml": (200, rssFeed)])
        let feeds = try await FeedResolver(http: http).resolve("https://lemmy.example/c/swift")
        #expect(feeds == [DiscoveredFeed(url: URL(string: "https://lemmy.example/feeds/c/swift.xml?sort=Hot")!, title: "Example community", provider: .rss)])
        #expect(feeds.first?.platform == .lemmy)
        #expect(http.requests.count == 1, "the PeerTube probe is not needed once Lemmy answers")
    }

    @Test func peertubeProbeRunsWhenLemmyPathIsMissing() async throws {
        let http = router([
            "tube.example/feeds/c/films.xml": (200, page("")),  // an SPA page is not a feed
            "tube.example/feeds/videos.xml": (200, atomFeed),
        ])
        let feeds = try await FeedResolver(http: http).resolve("https://tube.example/c/films")
        #expect(feeds.map(\.url) == [URL(string: "https://tube.example/feeds/videos.xml?videoChannelName=films")!])
        #expect(feeds.first?.platform == .peertube)
        #expect(http.requests.map(\.url.path) == ["/feeds/c/films.xml", "/feeds/videos.xml"])
    }

    @Test func probesFallBackToGenericDiscovery() async throws {
        let http = router([
            "blog.example/c/notes": (200, page(#"<link rel="alternate" type="application/atom+xml" href="/notes.atom">"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("https://blog.example/c/notes")
        #expect(feeds.map(\.url) == [URL(string: "https://blog.example/notes.atom")!])
        #expect(feeds.first?.platform == .web)
    }

    @Test func genericFeedURLIsReturnedWithItsTitle() async throws {
        let http = router(["example.com/feed.xml": (200, rssFeed)])
        let feeds = try await FeedResolver(http: http).resolve("example.com/feed.xml?utm_source=x")
        #expect(feeds == [DiscoveredFeed(url: URL(string: "https://example.com/feed.xml")!, title: "Example community", provider: .rss)])
    }

    @Test func discoveredFeedsOnPrivateHostsAreDropped() async throws {
        let http = router([
            "example.com/": (200, page("""
            <link rel="alternate" type="application/rss+xml" href="https://10.0.0.1/feed">
            <link rel="alternate" type="application/rss+xml" href="http://example.com/insecure">
            <link rel="alternate" type="application/rss+xml" href="https://example.com/feed">
            """)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("https://example.com/")
        #expect(feeds.map(\.url) == [URL(string: "https://example.com/feed")!])
    }

    @Test func unsupportedAndInvalidInputThrowWithoutFetching() async throws {
        let http = router([:])
        let resolver = FeedResolver(http: http)
        await #expect(throws: GwydionError.unsupported(SourcePlatform.reddit.addHint)) { try await resolver.resolve("r/swift") }
        await #expect(throws: GwydionError.self) { try await resolver.resolve("https://192.168.0.2/feed") }
        await #expect(throws: GwydionError.self) { try await resolver.resolve("http://example.com/feed") }
        #expect(http.requests.isEmpty)
    }

    @Test func nothingFoundIsReportedAsUnsupported() async throws {
        let http = router(["example.com/": (200, page(""))])
        await #expect(throws: GwydionError.unsupported("No RSS, Atom or JSON Feed was found at that address.")) {
            try await FeedResolver(http: http).resolve("example.com/")
        }
    }

    @Test func networkFailuresAreNotHiddenAsNoFeed() async throws {
        let http = StubHTTPClient { _ in throw GwydionError.offline }
        await #expect(throws: GwydionError.offline) { try await FeedResolver(http: http).resolve("example.com") }
        let limited = router(["example.com/": (429, "")])
        await #expect(throws: GwydionError.rateLimited(retryAfter: nil)) { try await FeedResolver(http: limited).resolve("example.com/") }

    }

    @Test func aLaterProbeMissDoesNotHideAnEarlierRateLimit() async throws {
        // The profile page is rate limited; the GoToSocial fallback probe then 404s. The user must hear "rate limited".
        let http = router(["social.example/@example": (429, "")])
        await #expect(throws: GwydionError.rateLimited(retryAfter: nil)) {
            try await FeedResolver(http: http).resolve("@example@social.example")
        }
        #expect(http.requests.count == 2)
    }
}

@Suite("Feed Accept header")
struct FeedAcceptTests {
    @Test func sourceFormatIsRequestedFirst() async throws {
        let http = StubHTTPClient { request in
            HTTPResponse(statusCode: 200, headers: [:], body: Data(atomFeed.utf8), finalURL: request.url)
        }
        let connector = OpenFeedConnector(httpClient: http)
        let github = Source(id: "g", feedURL: URL(string: "https://github.com/example")!, title: "G", provider: .atom)
        _ = try await connector.fetch(FetchRequest(source: github, cursor: nil, pageSize: 10))
        let tag = Source(id: "t", feedURL: URL(string: "https://mastodon.example/tags/swift")!, title: "T", provider: .rss)
        _ = try await connector.fetch(FetchRequest(source: tag, cursor: nil, pageSize: 10))
        let accepts = http.requests.compactMap { $0.headers["Accept"] }
        #expect(accepts.count == 2)
        #expect(accepts[0].hasPrefix("application/atom+xml,"))
        #expect(accepts[1].hasPrefix("application/rss+xml,"))
        #expect(!accepts[0].contains("application/json"), "GitHub answers 410 to JSON in the user timeline Accept header")
    }
}

@Suite("NodeInfo detection")
struct NodeInfoTests {
    private func server(index: String, documentPath: String = "/nodeinfo/2.1", document: String) -> StubHTTPClient {
        router(["social.example/.well-known/nodeinfo": (200, index), "social.example\(documentPath)": (200, document)])
    }

    private let index21 = #"{"links":[{"rel":"http://nodeinfo.diaspora.software/ns/schema/2.0","href":"https://social.example/nodeinfo/2.0"},{"rel":"http://nodeinfo.diaspora.software/ns/schema/2.1","href":"https://social.example/nodeinfo/2.1"}]}"#

    @Test func picksTheHighestSupportedSchema() async throws {
        let http = server(index: index21, document: #"{"version":"2.1","software":{"name":"gotosocial","version":"0.20.0"}}"#)
        let software = try await NodeInfoClient(http: http).detect(server: URL(string: "https://social.example")!)
        #expect(software == ServerSoftware(name: "gotosocial", version: "0.20.0"))
        #expect(software.displayName == "GoToSocial")
        #expect(software.mastodonAPI == .documented(scopes: "read:statuses read:accounts"))
        #expect(http.requests.map(\.url.path) == ["/.well-known/nodeinfo", "/nodeinfo/2.1"])
        #expect(http.requests.allSatisfy { $0.headers["Accept"] == "application/json" && $0.maxResponseBytes == 64 * 1024 })
    }

    @Test(arguments: [
        ("mastodon", nil, FediverseSoftware.mastodon, MastodonAPICompatibility.documented(scopes: "read:statuses read:accounts")),
        ("pixelfed", nil, .pixelfed, .documented(scopes: "read")),
        ("pleroma", nil, .pleroma, .documented(scopes: "read:statuses read:accounts")),
        ("pleroma", "https://akkoma.dev/AkkomaGang/akkoma", .akkoma, .documented(scopes: "read:statuses read:accounts")),
        ("akkoma", nil, .akkoma, .documented(scopes: "read:statuses read:accounts")),
        ("lemmy", nil, .lemmy, .incompatible),
        ("peertube", nil, .peertube, .incompatible),
        ("misskey", nil, .other, .unverified),
    ])
    func softwareFamilies(name: String, repository: String?, kind: FediverseSoftware, api: MastodonAPICompatibility) throws {
        let repo = repository.map { #","repository":"\#($0)""# } ?? ""
        let software = try NodeInfoClient.software(fromDocument: Data(#"{"software":{"name":"\#(name)","version":"1"\#(repo)}}"#.utf8))
        #expect(software.kind == kind)
        #expect(software.mastodonAPI == api)
    }

    @Test func rejectsInvalidDocuments() {
        #expect(throws: GwydionError.self) { try NodeInfoClient.software(fromDocument: Data(#"{"software":{"name":"Not Valid"}}"#.utf8)) }
        #expect(throws: GwydionError.self) { try NodeInfoClient.software(fromDocument: Data("[]".utf8)) }
        #expect(throws: GwydionError.self) { try NodeInfoClient.documentURL(fromIndex: Data(#"{"links":[{"rel":"http://nodeinfo.diaspora.software/ns/schema/1.0","href":"https://social.example/n"}]}"#.utf8)) }
    }

    @Test func refusesNodeInfoLinksToPrivateOrInsecureHosts() {
        for href in ["https://127.0.0.1/nodeinfo/2.1", "http://social.example/nodeinfo/2.1", "https://metadata.internal/x"] {
            let index = Data(#"{"links":[{"rel":"http://nodeinfo.diaspora.software/ns/schema/2.1","href":"\#(href)"}]}"#.utf8)
            #expect(throws: GwydionError.self, "\(href)") { try NodeInfoClient.documentURL(fromIndex: index) }
        }
    }
}

@Suite("Mastodon-compatible sign-in")
struct MastodonCompatibleSignInTests {
    private actor NoAccounts: AccountRepository, SourceRepository {
        func listAccounts() async throws -> [Account] { [] }
        func account(id: String) async throws -> Account? { nil }
        func upsertAccount(_ account: Account) async throws {}
        func removeAccount(id: String) async throws {}
        func listSources() async throws -> [Source] { [] }
        func source(id: String) async throws -> Source? { nil }
        func upsertSource(_ source: Source) async throws {}
        func updateSourceHealth(id: String, health: SourceHealth, lastFetchedAt: Date?, errorMessage: String?) async throws {}
        func setSourcePaused(id: String, isPaused: Bool) async throws {}
        func removeSource(id: String) async throws {}
        func cursor(forSourceID sourceID: String) async throws -> FetchCursor? { nil }
        func deferFetch(sourceID: String, until: Date) async throws {}
    }

    private func service(_ http: StubHTTPClient) -> AccountService {
        let repo = NoAccounts()
        return AccountService(accounts: repo, sources: repo, credentials: InMemoryCredentialStore(), mastodon: MastodonClient(http: http))
    }

    private func app(_ name: String) -> [String: (Int, String)] {
        [
            "pics.example/.well-known/nodeinfo": (200, #"{"links":[{"rel":"http://nodeinfo.diaspora.software/ns/schema/2.0","href":"https://pics.example/api/nodeinfo/2.0.json"}]}"#),
            "pics.example/api/nodeinfo/2.0.json": (200, #"{"software":{"name":"\#(name)","version":"0.12.4"}}"#),
            "pics.example/api/v1/apps": (200, #"{"client_id":"cid","client_secret":"secret"}"#),
        ]
    }

    @Test func pixelfedUsesItsDocumentedReadScopeAndReportsItsName() async throws {
        let http = router(app("pixelfed"))
        let pending = try await service(http).beginMastodonLogin(serverInput: "pics.example")
        #expect(pending.software?.displayName == "Pixelfed")
        #expect(pending.scopes == "read")
        let registration = try #require(http.requests.first { $0.url.path == "/api/v1/apps" })
        let body = try #require(try JSONSerialization.jsonObject(with: registration.body ?? Data()) as? [String: Any])
        #expect(body["scopes"] as? String == "read")
        #expect(body["redirect_uris"] as? String == "app.gwydion://oauth/mastodon")
        let query = URLComponents(url: pending.authorizationURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "scope" }?.value == "read")
    }

    @Test func serverWithoutNodeInfoSignsInAsMastodon() async throws {
        let http = router(["pics.example/api/v1/apps": (200, #"{"client_id":"cid","client_secret":"secret"}"#)])
        let pending = try await service(http).beginMastodonLogin(serverInput: "@alice@pics.example")
        #expect(pending.software == nil)
        #expect(pending.scopes == MastodonClient.scopes)
    }

    @Test func incompatibleSoftwareIsRefusedBeforeRegistration() async throws {
        let http = router(app("lemmy"))
        await #expect(throws: GwydionError.unsupported("Lemmy servers do not offer the Mastodon sign-in Gwydion uses.")) {
            try await service(http).beginMastodonLogin(serverInput: "pics.example")
        }
        #expect(!http.requests.contains { $0.url.path == "/api/v1/apps" })
    }

    @Test func detectionForDisplayBeforeSignIn() async throws {
        let detected = try await service(router(app("gotosocial"))).detectServerSoftware(serverInput: "https://pics.example/")
        #expect(detected?.kind == .gotosocial)
        await #expect(throws: GwydionError.self) { try await service(router([:])).detectServerSoftware(serverInput: "localhost") }
    }
}

// MARK: - Through the real SSRF-safe client (URLProtocol stub pattern from GwydionNetworking tests)

private struct TableResolver: HostResolver {
    let table: [String: [IPAddress]]
    func resolve(_ host: String) async throws -> [IPAddress] {
        guard let addresses = table[host] else { throw GwydionError.offline }
        return addresses
    }
}

final class ProviderStubURLProtocol: URLProtocol, @unchecked Sendable {
    static let log = Mutex<[URL]>([])
    static let routes = Mutex<[String: (Int, [String: String], String)]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.log.withLock { $0.append(url) }
        let route = Self.routes.withLock { $0[(url.host ?? "") + url.path] } ?? (404, [:], "")
        let response = HTTPURLResponse(url: url, statusCode: route.0, httpVersion: "HTTP/1.1", headerFields: route.1)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(route.2.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Provider resolution over URLSessionHTTPClient", .serialized)
struct ProviderResolutionIntegrationTests {
    private func resolver() -> FeedResolver {
        let dns = TableResolver(table: [
            "lemmy.example": [.v4(93 << 24 | 184 << 16 | 216 << 8 | 34)],
            "trap.example": [.v4(10 << 24 | 7)],   // public name, private address
        ])
        return FeedResolver(http: URLSessionHTTPClient(resolver: dns, protocolClasses: [ProviderStubURLProtocol.self]))
    }

    @Test func lemmyCommunityResolvesThroughTheRealClient() async throws {
        ProviderStubURLProtocol.log.withLock { $0 = [] }
        ProviderStubURLProtocol.routes.withLock {
            $0 = ["lemmy.example/feeds/c/swift.xml": (200, ["Content-Type": "application/rss+xml"], rssFeed)]
        }
        let feeds = try await resolver().resolve("!swift@lemmy.example")
        #expect(feeds.map(\.url) == [URL(string: "https://lemmy.example/feeds/c/swift.xml?sort=Hot")!])
        #expect(feeds.first?.platform == .lemmy)
    }

    @Test func redirectToAPrivateAddressIsRefusedDuringResolution() async throws {
        ProviderStubURLProtocol.log.withLock { $0 = [] }
        ProviderStubURLProtocol.routes.withLock {
            $0 = ["lemmy.example/feeds/c/swift.xml": (302, ["Location": "https://trap.example/feeds/c/swift.xml"], "")]
        }
        await #expect(throws: GwydionError.self) { try await resolver().resolve("!swift@lemmy.example") }
        #expect(ProviderStubURLProtocol.log.withLock { $0.map { $0.host ?? "" } } == ["lemmy.example"], "no request may reach the private address")
    }

    @Test func nameResolvingPrivatelyIsNeverContacted() async throws {
        ProviderStubURLProtocol.log.withLock { $0 = [] }
        await #expect(throws: GwydionError.self) { try await resolver().resolve("https://trap.example/c/swift") }
        #expect(ProviderStubURLProtocol.log.withLock { $0.isEmpty })
    }
}

// Issue #30: resolution of the round-2 providers with stubbed HTTP (ADR-0004). Nothing touches the network.
@Suite("Provider resolution, round 2")
struct ProviderResolutionRound2Tests {
    @Test(arguments: [
        ("example.wordpress.com", "https://example.wordpress.com/feed/", SourceProvider.rss, SourcePlatform.wordpress),
        ("example.blogspot.com/search/label/news", "https://example.blogspot.com/feeds/posts/default/-/news", .atom, .blogger),
        ("example.ghost.io/tag/news/", "https://example.ghost.io/tag/news/rss/", .rss, .ghost),
        ("example.bearblog.dev", "https://example.bearblog.dev/feed/", .atom, .bearBlog),
        ("example.micro.blog", "https://example.micro.blog/feed.xml", .rss, .microBlog),
        ("write.as/example", "https://write.as/example/feed/", .rss, .writeAs),
        ("arxiv.org/list/cs.AI/new", "https://rss.arxiv.org/rss/cs.AI", .rss, .arxiv),
        ("pypi.org/project/example", "https://pypi.org/rss/project/example/releases.xml", .rss, .pypi),
        ("itch.io/games/new-and-popular", "https://itch.io/games/new-and-popular.xml", .rss, .itchIO),
    ])
    func documentedFeedsNeedNoFetch(input: String, feed: String, format: SourceProvider, expected: SourcePlatform) async throws {
        let http = router([:])
        let feeds = try await FeedResolver(http: http).resolve(input)
        #expect(feeds == [DiscoveredFeed(url: URL(string: feed)!, title: nil, provider: format)])
        #expect(feeds.first?.platform == expected)
        #expect(http.requests.isEmpty)
    }

    @Test func gitlabProjectFeedsComeFromTheReleasesPage() async throws {
        let http = router([
            "gitlab.com/example/project/-/releases": (200, page(#"<link rel="alternate" type="application/atom+xml" title="project releases" href="/example/project/-/releases.atom" />"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("https://gitlab.com/example/project")
        #expect(feeds == [DiscoveredFeed(url: URL(string: "https://gitlab.com/example/project/-/releases.atom")!, title: "project releases", provider: .atom)])
        #expect(feeds.first?.platform == .gitlab)
        #expect(http.requests.count == 1)
    }

    @Test func gitlabGroupActivityComesFromItsPage() async throws {
        let http = router([
            "gitlab.com/example": (200, page(#"<link rel="alternate" type="application/atom+xml" title="Example activity" href="https://gitlab.com/example.atom" />"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("gitlab.com/example")
        #expect(feeds.map(\.url) == [URL(string: "https://gitlab.com/example.atom")!])
        #expect(feeds.first?.platform == .gitlab)
    }

    @Test func microBlogProfileUsesTheAdvertisedFeed() async throws {
        let http = router([
            "micro.blog/example": (200, page(#"<link rel="alternate" type="application/json" title="JSON Feed" href="https://micro.blog/posts/example" />"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("https://micro.blog/example")
        #expect(feeds.map(\.url) == [URL(string: "https://micro.blog/posts/example")!])
        #expect(feeds.first?.platform == .microBlog)
    }

    @Test func gotosocialFeedIsProbedWhenTheProfilePageAdvertisesNone() async throws {
        let http = router([
            "gts.example/@alice": (200, page("")),
            "gts.example/@alice/feed.rss": (200, rssFeed),
        ])
        let feeds = try await FeedResolver(http: http).resolve("@alice@gts.example")
        #expect(feeds.map(\.url) == [URL(string: "https://gts.example/@alice/feed.rss")!])
        #expect(feeds.first?.platform == .gotosocial)
        #expect(http.requests.map(\.url.path) == ["/@alice", "/@alice/feed.rss"])
    }

    @Test func mastodonProfileDoesNotProbeOnceThePageAdvertisesAFeed() async throws {
        let http = router([
            "mastodon.example/@alice": (200, page(#"<link rel="alternate" type="application/rss+xml" href="https://mastodon.example/@alice.rss">"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("@alice@mastodon.example")
        #expect(feeds.map(\.url) == [URL(string: "https://mastodon.example/@alice.rss")!])
        #expect(http.requests.count == 1)
    }

    @Test func excludedPlatformsThrowWithoutFetching() async throws {
        let http = router([:])
        let resolver = FeedResolver(http: http)
        await #expect(throws: GwydionError.unsupported(String(localized: "Vimeo has discontinued its RSS feeds.", bundle: .module))) {
            try await resolver.resolve("vimeo.com/example")
        }
        #expect(http.requests.isEmpty)
    }

    /// The resolver does not know the user's settings: the app refuses robots.txt services that are off before
    /// resolving, and its HTTP client refuses their hosts (issue #36). When on, they resolve like any page.
    @Test func robotsServicePagesResolveThroughTheirAdvertisedFeeds() async throws {
        let http = router([
            "lobste.rs/t/swift": (200, page(#"<link rel="alternate" type="application/rss+xml" title="Lobsters: swift" href="https://lobste.rs/t/swift.rss">"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("lobste.rs/t/swift")
        #expect(feeds.map(\.url) == [URL(string: "https://lobste.rs/t/swift.rss")!])
        #expect(feeds.first?.platform == .lobsters)
    }

    @Test func wikipediaFeaturedFeedsComeFromTheMainPage() async throws {
        let http = router([
            "en.wikipedia.org/": (200, page(#"<link rel="alternate" type="application/atom+xml" title="Wikipedia picture of the day feed" href="/w/api.php?action=featuredfeed&amp;feed=potd&amp;feedformat=atom">"#)),
        ])
        let feeds = try await FeedResolver(http: http).resolve("https://en.wikipedia.org/wiki/Main_Page")
        #expect(feeds.map(\.url) == [URL(string: "https://en.wikipedia.org/w/api.php?action=featuredfeed&feed=potd&feedformat=atom")!])
        #expect(feeds.first?.platform == .wikipedia)
        #expect(http.requests.map(\.url.path) == ["/"])
    }
}
