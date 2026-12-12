import Foundation
import GwydionCore

public struct DiscoveredFeed: Sendable, Equatable, Hashable {
    public let url: URL
    public let title: String?
    public let provider: SourceProvider

    public init(url: URL, title: String?, provider: SourceProvider) {
        self.url = url
        self.title = title
        self.provider = provider
    }
}

/// Discovers syndication feeds from standard HTML `<link rel="alternate">` elements.
/// Never contacts any third-party discovery service.
public enum FeedDiscovery {
    private static let supportedMIMEs: [String: SourceProvider] = [
        "application/rss+xml": .rss,
        "application/atom+xml": .atom,
        "application/feed+json": .jsonFeed,
        "application/json": .jsonFeed,
    ]

    public static func discover(
        inHTML html: String,
        baseURL: URL,
        policy: URLSafetyPolicy = .default
    ) -> [DiscoveredFeed] {
        // Search only up to the last `>`: an unterminated `<link` cannot match, and without the bound each one
        // would rescan the rest of the page (quadratic time on hostile HTML, issue #52).
        let lastTagEnd = (html as NSString).range(of: ">", options: .backwards)
        guard lastTagEnd.location != NSNotFound,
              let linkRegex = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive])
        else {
            return []
        }
        let range = NSRange(location: 0, length: NSMaxRange(lastTagEnd))
        var discovered: [DiscoveredFeed] = []
        var seen: Set<String> = []

        for match in linkRegex.matches(in: html, options: [], range: range) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            // Values come back entity-decoded (`&amp;` in query strings, as on Wikipedia's main page).
            let attrs = HTMLSanitizer.tagAttributes(tag)

            guard let rel = attrs["rel"]?.lowercased(),
                  rel.split(whereSeparator: { $0.isWhitespace }).contains("alternate"),
                  let rawType = attrs["type"]?.lowercased().split(separator: ";").first.map(String.init),
                  let provider = supportedMIMEs[rawType.trimmingCharacters(in: .whitespaces)],
                  let href = attrs["href"],
                  let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL,
                  let validated = try? URLValidator.validateFetchURL(resolved, policy: policy)
            else { continue }

            let canonical = URLValidator.canonicalize(validated)
            if seen.insert(canonical.absoluteString).inserted {
                let title = attrs["title"]
                discovered.append(DiscoveredFeed(url: canonical, title: title, provider: provider))
            }
        }
        return discovered
    }
}
