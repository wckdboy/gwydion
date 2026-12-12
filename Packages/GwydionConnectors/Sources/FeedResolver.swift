import Foundation
import GwydionCore
import GwydionNetworking

/// `Accept` headers for feed requests. Some servers serve a feed from a page URL by content
/// negotiation (Mastodon hashtag pages, GitHub's documented user timeline), and they disagree about
/// which types they understand, so the source's own format is asked for first (ADR-0004).
public enum FeedAccept {
    public static func header(preferring format: SourceProvider) -> String {
        switch format {
        case .atom:
            return "application/atom+xml, application/rss+xml;q=0.9, application/feed+json;q=0.8, application/xml;q=0.7, text/xml;q=0.7"
        case .jsonFeed:
            return "application/feed+json, application/json;q=0.9, application/rss+xml;q=0.8, application/atom+xml;q=0.8"
        case .rss, .demo, .mastodon, .bluesky:
            return "application/rss+xml, application/atom+xml;q=0.9, application/feed+json;q=0.8, application/xml;q=0.7, text/xml;q=0.7"
        }
    }

    static let page = "text/html, application/xhtml+xml;q=0.9, */*;q=0.5"
    static let feedOrPage = "application/rss+xml, application/atom+xml, application/feed+json;q=0.9, application/xml;q=0.8, text/xml;q=0.8, text/html;q=0.7, */*;q=0.5"
}

/// Resolves user input to subscribable feeds (ADR-0004): recognises the platform offline with
/// `ProviderRecognizer`, then fetches only what the plan needs through the SSRF-safe `HTTPClient`.
/// Unknown input falls back to generic discovery (the URL itself if it is a feed, otherwise the
/// page's `<link rel="alternate">` feeds). Never contacts a third-party discovery service.
public struct FeedResolver: Sendable {
    /// Pages are only scanned up to here; `<link>` elements live in `<head>`.
    static let pageScanBytes = 768 * 1024

    private let http: any HTTPClient
    private let policy: URLSafetyPolicy

    public init(http: any HTTPClient, policy: URLSafetyPolicy = .default) {
        self.http = http
        self.policy = policy
    }

    /// Recognition without network access, for live hints while the user types.
    public func recognize(_ input: String) -> ProviderRecognition {
        ProviderRecognizer.recognize(input, policy: policy)
    }

    /// Feeds for the input, most specific first. Throws `GwydionError.unsupported` with a localized
    /// reason for platforms without a public feed, `unsafeURL` for invalid or blocked input, and the
    /// underlying network error when nothing could be fetched at all.
    public func resolve(_ input: String) async throws -> [DiscoveredFeed] {
        switch recognize(input) {
        case let .invalid(reason):
            throw GwydionError.unsafeURL(reason)
        case let .unsupported(_, reason):
            throw GwydionError.unsupported(reason)
        case let .plan(plan):
            return try await execute(plan)
        }
    }

    public func execute(_ plan: ProviderPlan) async throws -> [DiscoveredFeed] {
        var lastError: Error?
        // The first error worth telling the user (rate limited, forbidden, offline…) wins: a later fallback probe
        // that simply finds nothing must not hide it behind "No feed was found".
        var reportable: GwydionError?
        for step in plan.steps {
            do {
                let feeds = try await run(step)
                if !feeds.isEmpty { return deduplicated(feeds) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if reportable == nil, let error = error as? GwydionError, Self.isReportable(error) { reportable = error }
            }
        }
        if let reportable { throw reportable }
        if let lastError, !(lastError is GwydionError) { throw lastError }
        throw GwydionError.unsupported(String(localized: "No RSS, Atom or JSON Feed was found at that address.", bundle: .module))
    }

    private static func isReportable(_ error: GwydionError) -> Bool {
        switch error {
        case .unauthorized, .forbidden, .rateLimited, .transient, .unsafeURL, .offline, .hostNotFound: true
        default: false
        }
    }

    private func run(_ step: ResolutionStep) async throws -> [DiscoveredFeed] {
        try Task.checkCancellation()
        switch step {
        case let .feed(url, format):
            return [DiscoveredFeed(url: url, title: nil, provider: format)]
        case let .probe(url, _):
            let response = try await http.perform(HTTPRequest(url: url, headers: ["Accept": FeedAccept.header(preferring: .rss)]))
            guard let feed = parsedFeed(response, requestedURL: url) else { return [] }
            return [feed]
        case let .discoverPage(url):
            let response = try await http.perform(HTTPRequest(url: url, headers: ["Accept": FeedAccept.page]))
            return discovered(in: response)
        case let .fetchOrDiscover(url):
            let response = try await http.perform(HTTPRequest(url: url, headers: ["Accept": FeedAccept.feedOrPage]))
            if let feed = parsedFeed(response, requestedURL: url) { return [feed] }
            return discovered(in: response)
        }
    }

    /// A response that parses as a feed. Keeps the requested URL unless a redirect moved it.
    private func parsedFeed(_ response: HTTPResponse, requestedURL: URL) -> DiscoveredFeed? {
        guard (200...299).contains(response.statusCode),
              let parsed = try? SyndicationParser.parse(
                  data: response.body,
                  sourceID: "probe",
                  feedURL: response.finalURL,
                  ingestedAt: Date(),
                  maxItems: 1
              )
        else { return nil }
        let url = ProviderRecognizer.documentedFeedURL(for: URLValidator.canonicalize(response.finalURL))
        return DiscoveredFeed(url: url, title: parsed.title.flatMap { $0.isEmpty ? nil : $0 }, provider: parsed.provider)
    }

    private func discovered(in response: HTTPResponse) -> [DiscoveredFeed] {
        guard (200...299).contains(response.statusCode) else { return [] }
        let html = String(decoding: response.body.prefix(Self.pageScanBytes), as: UTF8.self)
        return FeedDiscovery.discover(inHTML: html, baseURL: response.finalURL, policy: policy).map { feed in
            DiscoveredFeed(url: ProviderRecognizer.documentedFeedURL(for: feed.url), title: feed.title, provider: feed.provider)
        }
    }

    private func deduplicated(_ feeds: [DiscoveredFeed]) -> [DiscoveredFeed] {
        var seen = Set<String>()
        return feeds.filter { seen.insert($0.url.absoluteString).inserted }
    }
}
