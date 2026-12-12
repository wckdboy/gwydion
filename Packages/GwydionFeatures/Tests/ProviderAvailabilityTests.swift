import Foundation
import Synchronization
import Testing
import GwydionConnectors
import GwydionCore
@testable import GwydionFeatures
import GwydionNetworking
import GwydionStorage

// Issue #36: services whose robots.txt disallows feeds are a per-user opt-in, enforced at Add Source, OPML
// import, refresh and the HTTP destination check. Synthetic addresses only; nothing touches the network.

private func url(_ string: String) -> URL { URL(string: string)! }

/// One address per service, including subdomains and feed paths.
private let robotsAddresses: [(String, SourcePlatform)] = [
    ("https://www.flickr.com/services/feeds/photos_public.gne?tags=cats", .flickr),
    ("https://flic.kr/p/abc", .flickr),
    ("https://lobste.rs/rss", .lobsters),
    ("https://lobste.rs/t/swift.rss", .lobsters),
    ("https://stackoverflow.com/feeds/tag/swift", .stackExchange),
    ("https://unix.stackexchange.com/feeds", .stackExchange),
    ("https://superuser.com/feeds", .stackExchange),
    ("https://en.wikipedia.org/w/api.php?action=featuredfeed&feed=potd&feedformat=atom", .wikipedia),
    ("https://da.m.wikipedia.org/wiki/Forside", .wikipedia),
    ("https://codeberg.org/example/project/releases.rss", .codeberg),
]

@Suite("Provider availability")
struct ProviderAvailabilityTests {
    @Test func robotsServicesAreOffByDefaultAndRefusedOnEveryHost() {
        let off = ProviderAvailability(youTubeEnabled: false)
        for (address, platform) in robotsAddresses {
            #expect(!off.isAvailable(platform))
            let reason = off.refusal(for: url(address))
            #expect(reason == off.unavailableReason(platform), "\(address)")
            #expect(reason?.contains(platform.displayName) == true)
            #expect(reason?.contains("Settings") == true)
        }
    }

    @Test func turningOneServiceOnAllowsOnlyThatService() {
        let on = ProviderAvailability(youTubeEnabled: false, robotsOptIns: [.lobsters])
        #expect(on.isAvailable(.lobsters))
        #expect(on.refusal(for: url("https://lobste.rs/t/swift.rss")) == nil)
        #expect(on.refusal(for: url("https://stackoverflow.com/feeds")) != nil)
        #expect(!on.isAvailable(.codeberg))
        // YouTube keeps its own switch, Reddit stays unavailable.
        #expect(on.refusal(for: url("https://www.youtube.com/xml/feeds/videos.xml?channel_id=x")) != nil)
        #expect(!on.isAvailable(.reddit))
    }

    @Test func everyServiceOn() {
        let all = ProviderAvailability(youTubeEnabled: false, robotsOptIns: Set(SourcePlatform.robotsOptIn))
        for (address, platform) in robotsAddresses {
            #expect(all.isAvailable(platform))
            #expect(all.refusal(for: url(address)) == nil, "\(address)")
        }
    }

    @Test func otherHostsAreUnaffected() {
        let off = ProviderAvailability(youTubeEnabled: false)
        for address in [
            "https://example.com/feed.xml", "https://notlobste.rs/rss", "https://codeberg.org.example.com/feed",
            "https://live.staticflickr.com/1/2.jpg", "https://upload.wikimedia.org/a.png", "https://example.codeberg.page/feed.xml",
        ] {
            #expect(off.refusal(for: url(address)) == nil, "\(address)")
        }
        // Platforms outside the opt-in list in the set grant nothing.
        let bogus = ProviderAvailability(youTubeEnabled: false, robotsOptIns: [.youtube, .reddit])
        #expect(!bogus.isAvailable(.youtube) && !bogus.isAvailable(.reddit))
    }

    @Test func pickerOffersAServiceOnlyWhileOn() {
        let off = ProviderAvailability(youTubeEnabled: false)
        #expect(Set(off.offeredRecipes.map(\.platform)).isDisjoint(with: SourcePlatform.robotsOptIn))
        let on = ProviderAvailability(youTubeEnabled: false, robotsOptIns: [.stackExchange, .wikipedia])
        let offered = on.offeredRecipes.map(\.platform)
        #expect(offered.contains(.stackExchange) && offered.contains(.wikipedia))
        #expect(!offered.contains(.flickr))
    }

    @Test func reasonResolvesInDanish() {
        let name = "Lobsters"
        let resource = LocalizedStringResource(
            "\(name) is turned off because its robots.txt asks programs not to fetch its feeds. You can turn it on in Settings → Services that ask not to be fetched.",
            locale: Locale(identifier: "da"),
            bundle: .atURL(Bundle.module.bundleURL)
        )
        #expect(String(localized: resource).hasPrefix("Lobsters er slået fra"))
    }
}

@Suite("Robots.txt opt-in preferences")
@MainActor
struct RobotsOptInPreferencesTests {
    private func defaults() -> UserDefaults {
        let suite = "gwydion.tests.robots.\(UUID().uuidString)"
        return UserDefaults(suiteName: suite)!
    }

    @Test func offByDefaultPersistedAndMirroredByTheGate() {
        let store = defaults()
        let preferences = ReadingPreferences(defaults: store)
        #expect(preferences.robotsOptIns.isEmpty)
        #expect(preferences.providerGate.current.refusal(for: url("https://lobste.rs/rss")) != nil)

        preferences.robotsOptIns.insert(.lobsters)
        // The off-main-actor gate sees the change at once (refresh and HTTP checks read it).
        #expect(preferences.providerGate.current.refusal(for: url("https://lobste.rs/rss")) == nil)
        #expect(preferences.providerGate.current.refusal(for: url("https://codeberg.org/x.rss")) != nil)
        #expect(store.stringArray(forKey: "providers.robotsOptIns.enabled") == ["lobsters"])

        let reopened = ReadingPreferences(defaults: store)
        #expect(reopened.robotsOptIns == [.lobsters])
        #expect(reopened.providerGate.current.isAvailable(.lobsters))

        reopened.robotsOptIns.remove(.lobsters)
        #expect(reopened.providerGate.current.refusal(for: url("https://lobste.rs/rss")) != nil)
        #expect(ReadingPreferences(defaults: store).robotsOptIns.isEmpty)
    }

    @Test func unknownStoredIdentifiersAreIgnored() {
        let store = defaults()
        store.set(["codeberg", "youtube", "mystery"], forKey: "providers.robotsOptIns.enabled")
        let preferences = ReadingPreferences(defaults: store)
        #expect(preferences.robotsOptIns == [.codeberg])
        #expect(!preferences.allowYouTube)
    }
}

/// Records requests; answers a page that advertises a feed, or the feed itself.
private final class RecordingHTTPClient: HTTPClient, Sendable {
    private let log = Mutex<[URL]>([])
    var requested: [URL] { log.withLock { $0 } }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        log.withLock { $0.append(request.url) }
        let body: String
        if request.url.path.hasSuffix(".rss") || request.url.path.hasSuffix("feed.xml") {
            body = """
            <?xml version="1.0"?><rss version="2.0"><channel><title>Example</title><link>https://example.com/</link>
            <item><title>One</title><link>https://example.com/1</link><guid>1</guid></item></channel></rss>
            """
        } else {
            body = #"<!doctype html><html><head><link rel="alternate" type="application/rss+xml" title="Example" href="\#(request.url.absoluteString).rss"></head></html>"#
        }
        return HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8), finalURL: request.url)
    }
}

@Suite("Robots.txt opt-in enforcement", .serialized)
@MainActor
struct RobotsOptInEnforcementTests {
    private func model(optIns: Set<SourcePlatform> = []) async throws -> (AppModel, RecordingHTTPClient) {
        let preferences = ReadingPreferences(defaults: UserDefaults(suiteName: "gwydion.tests.enforce.\(UUID().uuidString)")!)
        preferences.robotsOptIns = optIns
        let http = RecordingHTTPClient()
        return (AppModel(store: try await GwydionStore.openInMemory(), httpClient: http, preferences: preferences), http)
    }

    @Test func addSourceRefusesAServiceThatIsOffWithoutARequest() async throws {
        let (model, http) = try await model()
        let reason = ProviderAvailability(youTubeEnabled: false).unavailableReason(.lobsters)
        await #expect(throws: GwydionError.unsupported(reason)) { _ = try await model.discoverFeeds(from: "lobste.rs/t/swift") }
        await #expect(throws: GwydionError.self) { _ = try await model.discoverFeeds(from: "https://codeberg.org/example/project") }
        #expect(http.requested.isEmpty)
    }

    @Test func addSourceResolvesAServiceThatIsOn() async throws {
        let (model, http) = try await model(optIns: [.lobsters])
        let feeds = try await model.discoverFeeds(from: "lobste.rs/t/swift")
        #expect(feeds.map(\.url) == [url("https://lobste.rs/t/swift.rss")])
        #expect(feeds.first?.platform == .lobsters)
        #expect(http.requested.map(\.host) == ["lobste.rs"])
    }

    @Test func opmlImportSkipsServicesThatAreOffAndCountsThem() async throws {
        let opml = Data("""
        <?xml version="1.0"?><opml version="2.0"><head><title>t</title></head><body>
          <outline type="rss" text="Lobsters" xmlUrl="https://lobste.rs/rss"/>
          <outline type="rss" text="Swift on SO" xmlUrl="https://stackoverflow.com/feeds/tag/swift"/>
          <outline type="rss" text="Example" xmlUrl="https://example.com/feed.xml"/>
        </body></opml>
        """.utf8)
        let (off, offHTTP) = try await model()
        let summary = try #require(await off.importOPML(opml))
        #expect(summary.imported == 1)
        #expect(summary.unavailable == 2)
        #expect(off.sources.map(\.feedURL) == [url("https://example.com/feed.xml")])
        #expect(offHTTP.requested.allSatisfy { $0.host == "example.com" })

        let (on, _) = try await model(optIns: [.lobsters, .stackExchange])
        let onSummary = try #require(await on.importOPML(opml))
        #expect(onSummary.imported == 3)
        #expect(onSummary.unavailable == 0)
    }

    @Test func existingSourcesOfAServiceThatIsOffAreKeptButNotRefreshed() async throws {
        let (model, http) = try await model()
        let feed = url("https://codeberg.org/example/project/releases.rss")
        let source = Source(id: ContentHasher.stableSourceID(feedURL: feed), feedURL: feed, title: "Project", groupName: "General", provider: .rss)
        try await model.store.upsertSource(source)
        let result = await model.coordinator.refresh(sourceID: source.id, reason: .manualRefresh)
        #expect(result?.outcome == .unsupported)
        #expect(http.requested.isEmpty)

        model.preferences.robotsOptIns.insert(.codeberg)
        let resumed = await model.coordinator.refresh(sourceID: source.id, reason: .manualRefresh)
        #expect(resumed?.outcome != .unsupported)
        #expect(http.requested == [feed])
    }
}

// The app's real HTTP client with the app's destination rule: a redirect cannot reach a service that is off.

private struct FixedResolver: HostResolver {
    func resolve(_ host: String) async throws -> [IPAddress] { [.v4(93 << 24 | 184 << 16 | 216 << 8 | 34)] }
}

final class RobotsStubURLProtocol: URLProtocol, @unchecked Sendable {
    static let log = Mutex<[URL]>([])
    static let routes = Mutex<[String: (Int, [String: String], String)]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.log.withLock { $0.append(url) }
        let route = Self.routes.withLock { $0[url.host ?? ""] } ?? (404, [:], "")
        let response = HTTPURLResponse(url: url, statusCode: route.0, httpVersion: "HTTP/1.1", headerFields: route.1)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(route.2.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Robots.txt opt-in destination check", .serialized)
@MainActor
struct RobotsOptInDestinationTests {
    @Test func redirectToAServiceThatIsOffIsRefusedBeforeAnyRequest() async throws {
        RobotsStubURLProtocol.log.withLock { $0 = [] }
        RobotsStubURLProtocol.routes.withLock {
            $0 = [
                "start.example": (302, ["Location": "https://lobste.rs/rss"], ""),
                "lobste.rs": (200, ["Content-Type": "application/rss+xml"], "<rss/>"),
            ]
        }
        let preferences = ReadingPreferences(defaults: UserDefaults(suiteName: "gwydion.tests.redirect.\(UUID().uuidString)")!)
        let client = URLSessionHTTPClient(
            resolver: FixedResolver(),
            protocolClasses: [RobotsStubURLProtocol.self],
            refusesDestination: AppModel.destinationRule(preferences.providerGate)
        )
        let reason = preferences.providerAvailability.unavailableReason(.lobsters)
        await #expect(throws: GwydionError.unsupported(reason)) {
            _ = try await client.perform(HTTPRequest(url: url("https://start.example/feed")))
        }
        #expect(RobotsStubURLProtocol.log.withLock { $0 }.map(\.host) == ["start.example"])

        // Turned on, the same redirect is followed.
        RobotsStubURLProtocol.log.withLock { $0 = [] }
        preferences.robotsOptIns.insert(.lobsters)
        let response = try await client.perform(HTTPRequest(url: url("https://start.example/feed")))
        #expect(response.statusCode == 200)
        #expect(RobotsStubURLProtocol.log.withLock { $0 }.map(\.host) == ["start.example", "lobste.rs"])
    }
}

@Suite("Provider switches and trailing root dots")
struct TrailingDotTests {
    /// `music.youtube.com.` is the same host as `music.youtube.com` (a fully qualified name), and resolves and
    /// connects the same; a switched-off service must not be reachable by adding the dot (issue #52).
    @Test("A switched-off service is refused with or without a trailing dot", arguments: [
        "https://www.youtube.com./feeds/videos.xml?channel_id=UC1",
        "https://music.youtube.com./watch?v=1",
        "https://music.youtube.com../watch?v=1",
        "https://i.ytimg.com./vi/1/hqdefault.jpg",
        "https://yt3.ggpht.com./a.jpg",
        "https://old.reddit.com./r/swift/.rss",
        "https://en.wikipedia.org./w/index.php?title=Special:RecentChanges&feed=atom",
        "https://lobste.rs./rss",
    ])
    func trailingDotIsRefused(address: String) throws {
        let off = ProviderAvailability(youTubeEnabled: false)
        let url = try #require(URL(string: address))
        #expect(off.refusal(for: url) != nil, "\(address) was not refused")
    }

    @Test("Platform labels ignore a trailing dot")
    func identifyIgnoresTrailingDot() throws {
        for address in ["https://music.youtube.com/", "https://old.reddit.com/r/x/.rss", "https://staff.tumblr.com/rss",
                        "https://blog.medium.com/feed", "https://news.substack.com/feed", "https://x.wordpress.com/feed/",
                        "https://x.blogspot.com/feeds/posts/default", "https://x.ghost.io/rss/", "https://export.arxiv.org/rss/cs",
                        "https://x.itch.io/feed", "https://vimeo.com/x", "https://x.micro.blog/feed.xml"] {
            let plain = try #require(URL(string: address))
            let dotted = try #require(URL(string: address.replacingOccurrences(of: ".com/", with: ".com./")
                .replacingOccurrences(of: ".org/", with: ".org./").replacingOccurrences(of: ".io/", with: ".io./")
                .replacingOccurrences(of: ".blog/", with: ".blog./")))
            #expect(SourcePlatform.identify(feedURL: dotted, provider: .rss) == SourcePlatform.identify(feedURL: plain, provider: .rss),
                    "\(dotted)")
        }
    }
}
