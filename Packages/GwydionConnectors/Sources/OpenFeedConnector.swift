import Foundation
import GwydionCore
import GwydionNetworking

public final class OpenFeedConnector: FeedConnector, Sendable {
    public let capabilities: ConnectorCapabilities = .openFeedDefault

    private let httpClient: HTTPClient
    private let clock: Clock

    public init(httpClient: HTTPClient, clock: Clock = SystemClock()) {
        self.httpClient = httpClient
        self.clock = clock
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchPage {
        // The source's own format first: some feeds are served from page URLs by content negotiation.
        var headers: [String: String] = ["Accept": FeedAccept.header(preferring: request.source.provider)]
        if let etag = request.cursor?.etag, !etag.isEmpty {
            headers["If-None-Match"] = etag
        }
        if let lastModified = request.cursor?.lastModified, !lastModified.isEmpty {
            headers["If-Modified-Since"] = lastModified
        }

        let httpRequest = HTTPRequest(url: request.source.feedURL, headers: headers)
        let response = try await httpClient.perform(httpRequest)

        let nextCursor = FetchCursor(
            sourceID: request.source.id,
            opaqueCursor: request.cursor?.opaqueCursor,
            etag: response.headerValue(for: "ETag") ?? request.cursor?.etag,
            lastModified: response.headerValue(for: "Last-Modified") ?? request.cursor?.lastModified,
            retryAfter: nil
        )

        if response.statusCode == 304 {
            return FetchPage(
                items: [],
                nextCursor: nextCursor,
                notModified: true,
                resolvedSourceTitle: nil,
                resolvedSiteURL: nil,
                warnings: []
            )
        }

        let parsed = try SyndicationParser.parse(
            data: response.body,
            sourceID: request.source.id,
            feedURL: response.finalURL,
            ingestedAt: clock.now(),
            maxItems: request.pageSize
        )

        return FetchPage(
            items: parsed.items,
            nextCursor: nextCursor,
            notModified: false,
            resolvedSourceTitle: parsed.title,
            resolvedSiteURL: parsed.siteURL,
            warnings: parsed.warnings
        )
    }
}
