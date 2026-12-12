import Foundation
import Testing
import GwydionCore
import GwydionNetworking
@testable import GwydionConnectors

private let feedURL = URL(string: "https://example.com/feed.xml")!
private let source = Source(id: "src_open", feedURL: feedURL, title: "Example")
private let fetchTime = Date(timeIntervalSince1970: 1_800_000_000)

private let smallRSS = """
<rss version="2.0"><channel><title>Fetched Title</title><link>https://example.com/</link>
<item><guid>a</guid><title>A</title><pubDate>Tue, 10 Nov 2026 09:30:00 +0000</pubDate></item>
<item><guid>b</guid><title>B</title><pubDate>Tue, 10 Nov 2026 08:30:00 +0000</pubDate></item>
<item><guid>c</guid><title>C</title><pubDate>Tue, 10 Nov 2026 07:30:00 +0000</pubDate></item>
</channel></rss>
"""

@Suite("OpenFeedConnector")
struct OpenFeedConnectorTests {
    @Test("Sends conditional GET headers from the stored cursor; 304 yields notModified with no items")
    func notModified() async throws {
        let client = StubHTTPClient { request in
            HTTPResponse(statusCode: 304, headers: [:], body: Data(), finalURL: request.url)
        }
        let connector = OpenFeedConnector(httpClient: client, clock: FixedClock(date: fetchTime))
        let cursor = FetchCursor(
            sourceID: source.id,
            opaqueCursor: "opaque-1",
            etag: "\"v1\"",
            lastModified: "Tue, 10 Nov 2026 09:00:00 GMT"
        )

        let page = try await connector.fetch(FetchRequest(source: source, cursor: cursor))

        let request = try #require(client.requests.first)
        #expect(client.requests.count == 1)
        #expect(request.url == feedURL)
        #expect(request.method == "GET")
        #expect(request.headers["If-None-Match"] == "\"v1\"")
        #expect(request.headers["If-Modified-Since"] == "Tue, 10 Nov 2026 09:00:00 GMT")
        #expect(page.notModified)
        #expect(page.items.isEmpty)
        #expect(page.nextCursor?.etag == "\"v1\"")
        #expect(page.nextCursor?.lastModified == "Tue, 10 Nov 2026 09:00:00 GMT")
        #expect(page.nextCursor?.opaqueCursor == "opaque-1")
        #expect(page.nextCursor?.sourceID == source.id)
    }

    @Test("A 304 that carries a refreshed ETag updates the cursor")
    func notModifiedWithNewETag() async throws {
        let client = StubHTTPClient { request in
            HTTPResponse(statusCode: 304, headers: ["ETag": "\"v1b\""], body: Data(), finalURL: request.url)
        }
        let connector = OpenFeedConnector(httpClient: client, clock: FixedClock(date: fetchTime))
        let page = try await connector.fetch(
            FetchRequest(source: source, cursor: FetchCursor(sourceID: source.id, etag: "\"v1\""))
        )
        #expect(page.notModified)
        #expect(page.nextCursor?.etag == "\"v1b\"")
    }

    @Test("No cursor means no conditional headers; 200 parses items and stores the new validators")
    func freshFetch() async throws {
        let client = StubHTTPClient { request in
            HTTPResponse(
                statusCode: 200,
                headers: ["etag": "\"v2\"", "Last-Modified": "Wed, 11 Nov 2026 10:00:00 GMT"],
                body: Data(smallRSS.utf8),
                finalURL: request.url
            )
        }
        let connector = OpenFeedConnector(httpClient: client, clock: FixedClock(date: fetchTime))
        let page = try await connector.fetch(FetchRequest(source: source))

        let request = try #require(client.requests.first)
        #expect(request.headers["If-None-Match"] == nil)
        #expect(request.headers["If-Modified-Since"] == nil)
        #expect(!page.notModified)
        #expect(page.items.map(\.externalID) == ["a", "b", "c"])
        #expect(page.items.allSatisfy { $0.sourceID == source.id && $0.ingestedAt == fetchTime })
        #expect(page.nextCursor?.etag == "\"v2\"")
        #expect(page.nextCursor?.lastModified == "Wed, 11 Nov 2026 10:00:00 GMT")
        #expect(page.nextCursor?.retryAfter == nil)
        #expect(page.resolvedSourceTitle == "Fetched Title")
        #expect(page.resolvedSiteURL?.absoluteString == "https://example.com/")
    }

    @Test("200 without validators keeps the previous ones")
    func keepsOldValidators() async throws {
        let client = StubHTTPClient { request in
            HTTPResponse(statusCode: 200, headers: [:], body: Data(smallRSS.utf8), finalURL: request.url)
        }
        let connector = OpenFeedConnector(httpClient: client, clock: FixedClock(date: fetchTime))
        let page = try await connector.fetch(
            FetchRequest(source: source, cursor: FetchCursor(sourceID: source.id, etag: "\"old\"", lastModified: "old-lm"))
        )
        #expect(page.nextCursor?.etag == "\"old\"")
        #expect(page.nextCursor?.lastModified == "old-lm")
    }

    @Test("Empty validators in the cursor are not sent")
    func emptyValidators() async throws {
        let client = StubHTTPClient { request in
            HTTPResponse(statusCode: 304, headers: [:], body: Data(), finalURL: request.url)
        }
        let connector = OpenFeedConnector(httpClient: client)
        _ = try await connector.fetch(
            FetchRequest(source: source, cursor: FetchCursor(sourceID: source.id, etag: "", lastModified: ""))
        )
        let headers = try #require(client.requests.first?.headers)
        #expect(headers["If-None-Match"] == nil && headers["If-Modified-Since"] == nil)
        #expect(Set(headers.keys) == ["Accept"], "only the feed Accept header is sent")
    }

    @Test("pageSize bounds the parsed items")
    func pageSize() async throws {
        let client = StubHTTPClient { request in
            HTTPResponse(statusCode: 200, headers: [:], body: Data(smallRSS.utf8), finalURL: request.url)
        }
        let connector = OpenFeedConnector(httpClient: client)
        let page = try await connector.fetch(FetchRequest(source: source, pageSize: 2))
        #expect(page.items.map(\.externalID) == ["a", "b"])
    }

    @Test("Relative links resolve against the final (post-redirect) URL")
    func finalURLResolution() async throws {
        let rss = "<rss version=\"2.0\"><channel><title>T</title><item><title>R</title><link>/r</link></item></channel></rss>"
        let client = StubHTTPClient { _ in
            HTTPResponse(statusCode: 200, headers: [:], body: Data(rss.utf8), finalURL: URL(string: "https://moved.example.net/feeds/rss")!)
        }
        let connector = OpenFeedConnector(httpClient: client)
        let page = try await connector.fetch(FetchRequest(source: source))
        #expect(page.items.first?.canonicalURL?.absoluteString == "https://moved.example.net/r")
    }

    @Test("Client errors propagate unchanged", arguments: [
        GwydionError.unauthorized, .forbidden, .rateLimited(retryAfter: 60), .offline, .transient("boom"),
    ])
    func propagatesErrors(_ error: GwydionError) async {
        let client = StubHTTPClient { _ in throw error }
        let connector = OpenFeedConnector(httpClient: client)
        await #expect(throws: error) { try await connector.fetch(FetchRequest(source: source)) }
    }

    @Test("Malformed bodies surface as GwydionError.malformed")
    func malformedBody() async {
        let client = StubHTTPClient { request in
            HTTPResponse(statusCode: 200, headers: [:], body: Data("<html>nope</html>".utf8), finalURL: request.url)
        }
        let connector = OpenFeedConnector(httpClient: client)
        let error = await #expect(throws: GwydionError.self) { try await connector.fetch(FetchRequest(source: source)) }
        #expect(isMalformed(error))
    }

    @Test("Declares only honest open-feed capabilities")
    func capabilities() {
        let connector = OpenFeedConnector(httpClient: StubHTTPClient { _ in throw GwydionError.offline })
        #expect(connector.capabilities == .openFeedDefault)
        #expect(!connector.capabilities.contains(.write))
    }
}

@Suite("DemoFeedConnector")
struct DemoFeedConnectorTests {
    static let reference = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Bundle has three clearly-labelled synthetic sources with items")
    func bundleShape() {
        let bundle = DemoFeedFixtures.makeBundle(referenceDate: Self.reference)
        #expect(bundle.sources.count == 3)
        #expect(bundle.sources.allSatisfy { $0.provider == .demo && $0.title.contains("(Demo)") })
        #expect(bundle.sources.allSatisfy { $0.feedURL.host?.hasSuffix(".invalid") == true })
        #expect(Set(bundle.sources.map(\.id)) == Set(bundle.itemsBySourceID.keys))
        for source in bundle.sources {
            let items = bundle.itemsBySourceID[source.id] ?? []
            #expect(!items.isEmpty)
            #expect(items.allSatisfy { $0.sourceID == source.id && $0.publishedAt <= Self.reference })
            #expect(items.allSatisfy { $0.canonicalURL?.host?.hasSuffix(".invalid") == true })
        }
    }

    @Test("Bundle is deterministic for a reference date")
    func deterministic() {
        let a = DemoFeedFixtures.makeBundle(referenceDate: Self.reference)
        let b = DemoFeedFixtures.makeBundle(referenceDate: Self.reference)
        #expect(a.sources == b.sources)
        #expect(a.itemsBySourceID == b.itemsBySourceID)
    }

    @Test("Fetch serves bundle items for known sources, bounded by pageSize")
    func fetch() async throws {
        let bundle = DemoFeedFixtures.makeBundle(referenceDate: Self.reference)
        let connector = DemoFeedConnector(bundle: bundle)
        let source = bundle.sources[0]
        let page = try await connector.fetch(FetchRequest(source: source))
        #expect(page.items == bundle.itemsBySourceID[source.id])
        #expect(!page.notModified)
        let bounded = try await connector.fetch(FetchRequest(source: source, pageSize: 1))
        #expect(bounded.items.count == 1)
        #expect(connector.capabilities == [.readTimeline])
    }

    @Test("Unknown sources are notFound")
    func unknownSource() async {
        let connector = DemoFeedConnector(bundle: DemoFeedFixtures.makeBundle(referenceDate: Self.reference))
        let error = await #expect(throws: GwydionError.self) {
            try await connector.fetch(FetchRequest(source: source))
        }
        guard case .notFound? = error else {
            Issue.record("Expected notFound, got \(String(describing: error))")
            return
        }
    }
}
